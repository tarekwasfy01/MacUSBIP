//go:build darwin && cgo

// Copyright (c) 2026 Tarek Wasfy. All rights reserved.
package machost

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"time"
	"github.com/tarekwasfy01/MacUSBIP/internal/usbipclient"
)

// NativeControlEndpointWorker handles Apple's EP0 stages. Apple exposes one
// current Setup, Normal, or Status message at a time, so each stage is committed
// before the state machine is inspected again. USB/IP keeps a control request
// atomic; IN requests are sent after Setup and OUT requests after their data.
// All queue state belongs to dispatch; the socket operation runs off-queue.
type NativeControlEndpointWorker struct {
	bridge       NativeTransferBridge
	queue        *nativeStageQueue
	dispatch     func(func())
	done         chan struct{}
	closed       bool
	busy         bool
	paused       bool
	cancel       context.CancelFunc
	pauseWaiters []chan struct{}
	pending      bool
	setup        [8]byte
	input        bool
	lastToken    uint64
}

func NewNativeControlEndpointWorker(bridge NativeTransferBridge, queue *nativeStageQueue, dispatch func(func())) (*NativeControlEndpointWorker, error) {
	if bridge == nil || queue == nil || queue.endpoint != 0 || dispatch == nil {
		return nil, fmt.Errorf("invalid native control endpoint worker")
	}
	return &NativeControlEndpointWorker{bridge: bridge, queue: queue, dispatch: dispatch, done: make(chan struct{})}, nil
}

func (w *NativeControlEndpointWorker) Done() <-chan struct{} { return w.done }
func (w *NativeControlEndpointWorker) Doorbell()             { w.dispatch(w.pump) }
func (w *NativeControlEndpointWorker) Pause() <-chan struct{} {
	done := make(chan struct{})
	w.dispatch(func() {
		if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
			fmt.Fprintf(os.Stderr, "VCOM_EP0_PAUSE_APPLIED busy=%t paused=%t cancellable=%t\n", w.busy, w.paused, w.cancel != nil)
		}
		if w.closed {
			close(done)
			return
		}
		w.paused = true
		w.pauseWaiters = append(w.pauseWaiters, done)
		if w.cancel != nil {
			w.cancel()
		}
		if !w.busy {
			w.finishPause()
		}
	})
	return done
}
func (w *NativeControlEndpointWorker) Resume() {
	w.dispatch(func() {
		if !w.closed {
			w.paused = false
			w.pump()
		}
	})
}
func (w *NativeControlEndpointWorker) Close() { w.dispatch(w.stop) }
func (w *NativeControlEndpointWorker) finishPause() {
	for _, waiter := range w.pauseWaiters {
		close(waiter)
	}
	w.pauseWaiters = nil
}

func (w *NativeControlEndpointWorker) finishPausedCancellation(batch NativeQueueBatch, err error) bool {
	if !w.paused || !errors.Is(err, context.Canceled) {
		return false
	}
	// The endpoint is being quiesced. Keep the current HCI phase pending instead
	// of enqueueing EndpointStopped and then completing the same ring entry again
	// after resume. No native message or buffer is touched until the next doorbell.
	if !w.queue.Release(batch.Token) {
		w.stop()
		w.finishPause()
		return true
	}
	if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
		fmt.Fprintln(os.Stderr, "VCOM_EP0_PAUSE_CANCELLED_TRANSFER")
	}
	w.finishPause()
	return true
}
func (w *NativeControlEndpointWorker) stop() {
	if w.closed {
		return
	}
	w.closed = true
	if w.cancel != nil {
		w.cancel()
	}
	w.queue.Invalidate()
	if !w.busy {
		w.finishPause()
		close(w.done)
	}
}

func (w *NativeControlEndpointWorker) pump() {
	if w.closed || w.paused || w.busy {
		return
	}
	batch, err := w.queue.Capture()
	if errors.Is(err, ErrNativeQueueEmpty) {
		return
	}
	if err != nil {
		w.stop()
		return
	}
	if batch.Token == 0 || batch.Token <= w.lastToken || len(batch.Messages) != 1 {
		w.stop()
		return
	}
	w.lastToken = batch.Token
	m := batch.Messages[0]
	switch nativeMessageKind(m) {
	case 1: // SetupTransfer
		w.onSetup(batch, m)
	case 2: // NormalTransfer data stage
		w.onData(batch, m)
	case 3: // StatusTransfer
		w.onStatus(batch)
	default:
		w.finish(batch, 0, nil, fmt.Errorf("unsupported EP0 message"))
	}
}

func (w *NativeControlEndpointWorker) onSetup(batch NativeQueueBatch, m NativeMessage) {
	for i := range w.setup {
		w.setup[i] = byte(m.Data1 >> (8 * i))
	}
	w.input = w.setup[0]&0x80 != 0
	w.queue.setDirection(w.input)
	w.pending = true
	if binary.LittleEndian.Uint16(w.setup[6:8]) == 0 {
		// USB/IP represents a no-data control request as one atomic transaction.
		// Keep SETUP outstanding until that transaction finishes so EndpointPause
		// can stop/retry the whole request instead of replaying only its STATUS
		// stage (which the HCI state machine may already have retired).
		setup := w.setup
		w.busy = true
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		w.cancel = cancel
		go func() {
			defer cancel()
			_, transferErr := w.bridge.ControlDetailed(ctx, setup, nil)
			w.dispatch(func() {
				w.busy = false
				w.cancel = nil
				if w.closed {
					w.finishPause()
					close(w.done)
					return
				}
				if w.finishPausedCancellation(batch, transferErr) {
					return
				}
				if !errors.Is(transferErr, context.Canceled) || !w.paused {
					w.pending = false
				}
				w.finish(batch, 0, nil, transferErr)
			})
		}()
		return
	}
	// Complete SETUP before issuing USB/IP. The data stage carries requests
	// with wLength > 0.
	// This matches USB control-transfer ordering and keeps a paused/retried
	// data request from replaying the same SETUP ring entry twice.
	w.finish(batch, 0, nil, nil)
}

func (w *NativeControlEndpointWorker) onData(batch NativeQueueBatch, m NativeMessage) {
	if !w.pending {
		w.finish(batch, 0, nil, fmt.Errorf("EP0 data stage has no setup"))
		return
	}
	setup := w.setup
	var out []byte
	if !w.input {
		out = batch.Outbound[m.Data1]
		if uint32(len(out)) != m.Data0 || uint32(len(out)) != uint32(binary.LittleEndian.Uint16(setup[6:8])) {
			w.finish(batch, 0, nil, fmt.Errorf("EP0 OUT data length does not match setup"))
			return
		}
		out = append([]byte(nil), out...)
	}
	w.busy = true
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	w.cancel = cancel
	go func() {
		defer cancel()
		result, transferErr := w.bridge.ControlDetailed(ctx, setup, out)
		w.dispatch(func() {
			w.busy = false
			w.cancel = nil
			if w.closed {
				w.finishPause()
				close(w.done)
				return
			}
			if w.finishPausedCancellation(batch, transferErr) {
				return
			}
			actual := result.ActualLength
			input := map[uint64][]byte(nil)
			var usbError *usbipclient.USBTransferError
			trustedResult := transferErr == nil || errors.As(transferErr, &usbError)
			if actual > m.Data0 || w.input && uint32(len(result.Data)) != actual {
				transferErr = fmt.Errorf("invalid EP0 USB/IP completion length")
				trustedResult = false
			}
			if !trustedResult {
				actual = 0
			}
			if w.input {
				if trustedResult && actual > 0 {
					input = map[uint64][]byte{m.Data1: append([]byte(nil), result.Data[:actual]...)}
				}
			}
			w.finish(batch, actual, input, transferErr)
		})
	}()
}

func (w *NativeControlEndpointWorker) onStatus(batch NativeQueueBatch) {
	w.pending = false
	w.finish(batch, 0, nil, nil)
}

func (w *NativeControlEndpointWorker) finish(batch NativeQueueBatch, actual uint32, input map[uint64][]byte, transferErr error) {
	if w.closed {
		return
	}
	completions := []NativeCompletion{{Actual: actual, Requested: true}}
	if errors.Is(transferErr, context.Canceled) && w.paused {
		completions[0].Actual = 0
	}
	if !w.queue.Commit(batch.Token, completions, input, transferErr) {
		w.stop()
		if w.paused {
			w.finishPause()
		}
		return
	}
	if transferErr != nil {
		if errors.Is(transferErr, context.Canceled) && w.paused {
			w.finishPause()
			return
		}
		// USB errors complete the current phase with their mapped status and halt
		// the endpoint; transport failures also invalidate this conservative path.
		w.stop()
		if w.paused {
			w.finishPause()
		}
		return
	}
	if w.paused {
		w.finishPause()
		return
	}
	w.dispatch(w.pump)
}
