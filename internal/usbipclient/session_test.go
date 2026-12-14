package usbipclient

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

func readTestPacket(c net.Conn) ([48]byte, error) {
	var b [48]byte
	_, err := io.ReadFull(c, b[:])
	return b, err
}
func replyTestPacket(c net.Conn, request [48]byte, command uint32, status int32, data []byte) error {
	var b [48]byte
	binary.BigEndian.PutUint32(b[:4], command)
	copy(b[4:8], request[4:8])
	binary.BigEndian.PutUint32(b[20:24], uint32(status))
	if command == retSubmit {
		binary.BigEndian.PutUint32(b[24:28], uint32(len(data)))
		binary.BigEndian.PutUint32(b[32:36], 0xffffffff)
	}
	if _, err := c.Write(b[:]); err != nil {
		return err
	}
	if len(data) > 0 {
		_, err := c.Write(data)
		return err
	}
	return nil
}
func TestOutOfOrderTransfers(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	serverDone := make(chan error, 1)
	go func() {
		a, err := readTestPacket(peer)
		if err != nil {
			serverDone <- err
			return
		}
		b, err := readTestPacket(peer)
		if err != nil {
			serverDone <- err
			return
		}
		// Reverse completions; route data by endpoint rather than call order.
		for _, p := range [][48]byte{b, a} {
			if err = replyTestPacket(peer, p, retSubmit, 0, []byte{byte(binary.BigEndian.Uint32(p[16:20]))}); err != nil {
				serverDone <- err
				return
			}
		}
		serverDone <- nil
	}()
	type result struct {
		ep   byte
		data []byte
		err  error
	}
	results := make(chan result, 2)
	for _, ep := range []byte{1, 2} {
		go func(ep byte) {
			b, e := s.Transfer(ctx, uint32(ep), true, [8]byte{}, nil, 1)
			results <- result{ep, b, e}
		}(ep)
	}
	for i := 0; i < 2; i++ {
		r := <-results
		if r.err != nil || len(r.data) != 1 || r.data[0] != r.ep {
			t.Fatalf("misrouted response: %+v", r)
		}
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}

func TestTransferSerializesPeriodicInterval(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	done := make(chan error, 1)
	go func() {
		request, err := readTestPacket(peer)
		if err != nil {
			done <- err
			return
		}
		if got := binary.BigEndian.Uint32(request[36:40]); got != 8 {
			done <- errors.New("periodic interval was not serialized")
			return
		}
		if got := binary.BigEndian.Uint32(request[32:36]); got != 0 {
			done <- errors.New("non-isochronous transfer serialized an isochronous packet count")
			return
		}
		done <- replyTestPacket(peer, request, retSubmit, 0, []byte{7})
	}()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	result, err := s.TransferDetailedWithInterval(ctx, 1, true, [8]byte{}, nil, 1, 8)
	if err != nil || len(result.Data) != 1 || result.Data[0] != 7 {
		t.Fatalf("periodic transfer result=%+v err=%v", result, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestIsochronousTransferCarriesPacketDescriptorRoundTrip(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	wantPCM := []byte{0x10, 0x20, 0x30, 0x40}
	done := make(chan error, 1)
	go func() {
		var request [48]byte
		if _, err := io.ReadFull(peer, request[:]); err != nil {
			done <- err
			return
		}
		var payload [20]byte
		if _, err := io.ReadFull(peer, payload[:]); err != nil {
			done <- err
			return
		}
		if binary.BigEndian.Uint32(request[24:28]) != 4 || binary.BigEndian.Uint32(request[28:32]) != 123 ||
			binary.BigEndian.Uint32(request[32:36]) != 1 || binary.BigEndian.Uint32(request[36:40]) != 1 {
			done <- errors.New("isochronous request header mismatch")
			return
		}
		if !bytes.Equal(payload[:4], wantPCM) || binary.BigEndian.Uint32(payload[4:8]) != 0 ||
			binary.BigEndian.Uint32(payload[8:12]) != 4 || binary.BigEndian.Uint32(payload[12:16]) != 0 ||
			binary.BigEndian.Uint32(payload[16:20]) != 0 {
			done <- errors.New("isochronous payload/descriptor mismatch")
			return
		}
		var response [48]byte
		binary.BigEndian.PutUint32(response[:4], retSubmit)
		copy(response[4:8], request[4:8])
		binary.BigEndian.PutUint32(response[24:28], 4)
		binary.BigEndian.PutUint32(response[32:36], 1)
		if _, err := peer.Write(response[:]); err != nil {
			done <- err
			return
		}
		var descriptor [16]byte
		binary.BigEndian.PutUint32(descriptor[4:8], 4)
		binary.BigEndian.PutUint32(descriptor[8:12], 4)
		if _, err := peer.Write(descriptor[:]); err != nil {
			done <- err
			return
		}
		done <- nil
	}()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	completion, err := s.IsochronousTransferDetailed(ctx, 1, false, wantPCM, 4, 123, 1,
		[]IsoPacket{{Offset: 0, Length: 4}})
	if err != nil {
		t.Fatal(err)
	}
	if len(completion.IsoPackets) != 1 || completion.IsoPackets[0].ActualLength != 4 || completion.ActualLength != 4 {
		t.Fatalf("unexpected isochronous completion: %+v", completion)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestRejectNonzeroReplyReservedFields(t *testing.T) {
	for _, tc := range []struct {
		name   string
		offset int
	}{
		{name: "device", offset: 8},
		{name: "direction", offset: 12},
		{name: "endpoint", offset: 16},
	} {
		t.Run(tc.name, func(t *testing.T) {
			client, peer := net.Pipe()
			defer peer.Close()
			s := newSession(client, Device{Bus: 1, Number: 1})
			defer s.Close()
			go func() {
				request, err := readTestPacket(peer)
				if err != nil {
					return
				}
				var reply [48]byte
				binary.BigEndian.PutUint32(reply[:4], retSubmit)
				copy(reply[4:8], request[4:8])
				binary.BigEndian.PutUint32(reply[tc.offset:tc.offset+4], 1)
				binary.BigEndian.PutUint32(reply[24:28], 1)
				binary.BigEndian.PutUint32(reply[32:36], 0xffffffff)
				_, _ = peer.Write(reply[:])
				_, _ = peer.Write([]byte{1})
			}()
			ctx, cancel := context.WithTimeout(context.Background(), time.Second)
			defer cancel()
			if _, err := s.Transfer(ctx, 1, true, [8]byte{}, nil, 1); err == nil {
				t.Fatal("nonzero reply reserved field was accepted")
			}
		})
	}
}

func TestAcceptEchoedReplyIdentity(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	done := make(chan error, 1)
	go func() {
		request, err := readTestPacket(peer)
		if err != nil {
			done <- err
			return
		}
		var reply [48]byte
		binary.BigEndian.PutUint32(reply[:4], retSubmit)
		copy(reply[4:8], request[4:8])
		copy(reply[8:20], request[8:20])
		binary.BigEndian.PutUint32(reply[24:28], 1)
		binary.BigEndian.PutUint32(reply[32:36], 0xffffffff)
		if _, err := peer.Write(reply[:]); err == nil {
			_, err = peer.Write([]byte{9})
		}
		done <- err
	}()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	data, err := s.Transfer(ctx, 2, true, [8]byte{}, nil, 1)
	if err != nil || len(data) != 1 || data[0] != 9 {
		t.Fatalf("echoed reply was rejected: data=%x err=%v", data, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestUnlinkKeepsSessionUsable(t *testing.T) {
	for _, completeFirst := range []bool{false, true} {
		name := "unlink-wins"
		if completeFirst {
			name = "completion-wins"
		}
		t.Run(name, func(t *testing.T) {
			client, peer := net.Pipe()
			defer peer.Close()
			s := newSession(client, Device{Bus: 1, Number: 1})
			defer s.Close()
			ctx, stop := context.WithTimeout(context.Background(), 2*time.Second)
			defer stop()
			transferCtx, cancel := context.WithCancel(ctx)
			defer cancel()
			received := make(chan struct{})
			settled := make(chan struct{})
			done := make(chan error, 1)
			go func() {
				original, err := readTestPacket(peer)
				if err != nil {
					done <- err
					return
				}
				close(received)
				unlink, err := readTestPacket(peer)
				if err != nil {
					done <- err
					return
				}
				if binary.BigEndian.Uint32(unlink[:4]) != cmdUnlink || binary.BigEndian.Uint32(unlink[20:24]) != binary.BigEndian.Uint32(original[4:8]) {
					done <- errors.New("bad UNLINK target")
					return
				}
				status := int32(-104)
				if completeFirst {
					if err = replyTestPacket(peer, original, retSubmit, 0, []byte{99}); err != nil {
						done <- err
						return
					}
					status = -2
				}
				if err = replyTestPacket(peer, unlink, retUnlink, status, nil); err != nil {
					done <- err
					return
				}
				close(settled)
				next, err := readTestPacket(peer)
				if err != nil {
					done <- err
					return
				}
				done <- replyTestPacket(peer, next, retSubmit, 0, []byte{42})
			}()
			canceled := make(chan error, 1)
			go func() { _, err := s.Transfer(transferCtx, 2, true, [8]byte{}, nil, 1); canceled <- err }()
			<-received
			cancel()
			if err := <-canceled; !errors.Is(err, context.Canceled) {
				t.Fatalf("cancel result: %v", err)
			}
			select {
			case <-settled:
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			}
			data, err := s.Transfer(ctx, 2, true, [8]byte{}, nil, 1)
			if err != nil || len(data) != 1 || data[0] != 42 {
				t.Fatalf("session unusable: %x %v", data, err)
			}
			if err := <-done; err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestUnlinkRejectsUnknownStatus(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	transferCtx, cancelTransfer := context.WithCancel(ctx)
	defer cancelTransfer()
	requestStarted := make(chan struct{})
	serverDone := make(chan error, 1)
	go func() {
		_, err := readTestPacket(peer)
		if err != nil {
			serverDone <- err
			return
		}
		close(requestStarted)
		unlink, err := readTestPacket(peer)
		if err == nil {
			err = replyTestPacket(peer, unlink, retUnlink, -5, nil)
		}
		serverDone <- err
	}()
	transferDone := make(chan error, 1)
	go func() {
		_, err := s.Transfer(transferCtx, 2, true, [8]byte{}, nil, 1)
		transferDone <- err
	}()
	select {
	case <-requestStarted:
	case <-ctx.Done():
		t.Fatal("transfer request was not received")
	}
	cancelTransfer()
	if err := <-transferDone; !errors.Is(err, context.Canceled) {
		t.Fatalf("transfer cancellation: %v", err)
	}
	select {
	case <-s.done:
	case <-ctx.Done():
		t.Fatal("session did not reject malformed RET_UNLINK")
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
	if err := s.sessionError(); err == nil || !strings.Contains(err.Error(), "invalid RET_UNLINK status") {
		t.Fatalf("unexpected session error: %v", err)
	}
}

func TestUnlinkStatusZeroKeepsCompletedSubmitPending(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	transferCtx, cancelTransfer := context.WithCancel(ctx)
	requestStarted := make(chan [48]byte, 1)
	serverDone := make(chan error, 1)
	go func() {
		submit, err := readTestPacket(peer)
		if err != nil {
			serverDone <- err
			return
		}
		requestStarted <- submit
		unlink, err := readTestPacket(peer)
		if err == nil {
			// Linux USB/IP uses status 0 when UNLINK races after the original
			// transfer completed. Deliver it first to exercise the exact ordering
			// that previously made the client discard the target sequence.
			err = replyTestPacket(peer, unlink, retUnlink, 0, nil)
		}
		if err == nil {
			err = replyTestPacket(peer, submit, retSubmit, 0, []byte{0x5a})
		}
		serverDone <- err
	}()
	transferDone := make(chan error, 1)
	go func() {
		_, err := s.Transfer(transferCtx, 2, true, [8]byte{}, nil, 1)
		transferDone <- err
	}()
	select {
	case <-requestStarted:
	case <-ctx.Done():
		t.Fatal("transfer request was not received")
	}
	cancelTransfer()
	if err := <-transferDone; !errors.Is(err, context.Canceled) {
		t.Fatalf("transfer cancellation: %v", err)
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
	select {
	case <-s.done:
		t.Fatalf("session failed after a valid RET_UNLINK/RET_SUBMIT race: %v", s.sessionError())
	case <-ctx.Done():
		t.Fatal("timed out waiting for raced replies")
	default:
	}
	if err := s.sessionError(); err != nil {
		t.Fatalf("session unusable after raced replies: %v", err)
	}
}

func TestUSBErrorDoesNotCloseSession(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() {
		p, err := readTestPacket(peer)
		if err != nil {
			done <- err
			return
		}
		if err = replyTestPacket(peer, p, retSubmit, -32, nil); err != nil {
			done <- err
			return
		}
		p, err = readTestPacket(peer)
		if err != nil {
			done <- err
			return
		}
		done <- replyTestPacket(peer, p, retSubmit, 0, []byte{7})
	}()
	if _, err := s.Transfer(ctx, 2, true, [8]byte{}, nil, 1); err == nil {
		t.Fatal("missing STALL")
	}
	b, err := s.Transfer(ctx, 2, true, [8]byte{}, nil, 1)
	if err != nil || len(b) != 1 || b[0] != 7 {
		t.Fatalf("STALL closed session: %x %v", b, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestEnumerationControlBusyIsPreservedForAttachReadiness(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	session := newSession(client, Device{Path: "/devices/usb1/1-1", BusID: "1-1", Bus: 1, Number: 1, Speed: SpeedFull, Vendor: 0x1234, Product: 0x5678})
	defer session.Close()
	report := DescriptorReport{
		Device:                  session.Device,
		DeviceDescriptor:        "120100020000000834127856000101020001",
		ConfigurationDescriptor: "0902190001010080320904000001ff00000007058102400000",
	}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	serverDone := make(chan error, 1)
	go func() {
		packet, readErr := readTestPacket(peer)
		if readErr == nil && packet[41] != 6 {
			readErr = errors.New("expected GET_DESCRIPTOR during enumeration")
		}
		if readErr == nil {
			readErr = replyTestPacket(peer, packet, retSubmit, -16, nil)
		}
		serverDone <- readErr
	}()
	_, err = bridge.ControlDetailed(context.Background(), [8]byte{0x80, 6, 0, 1, 0, 0, 18, 0}, nil)
	var transferError *USBTransferError
	if !errors.As(err, &transferError) || transferError.Status != -16 {
		t.Fatalf("expected original EBUSY status, got %v", err)
	}
	if bridge.Configured() {
		t.Fatal("bridge became configured after failed request")
	}
	if !errors.As(bridge.ConfigurationError(), &transferError) || transferError.Status != -16 {
		t.Fatalf("configuration diagnostic lost EBUSY: %v", bridge.ConfigurationError())
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}

func TestPersistentInterruptInputDetection(t *testing.T) {
	for _, test := range []struct {
		name, config string
		address      uint8
		want         bool
	}{
		{name: "interrupt input", config: "0902190001010080320904000001ff0000000705810304000a", address: 0x81, want: true},
		{name: "interrupt output", config: "0902190001010080320904000001ff0000000705010304000a", address: 0x01},
		{name: "bulk input", config: "0902190001010080320904000001ff00000007058102400000", address: 0x81},
	} {
		t.Run(test.name, func(t *testing.T) {
			client, peer := net.Pipe()
			defer peer.Close()
			session := newSession(client, Device{Path: "/devices/usb1/1-1", BusID: "1-1", Bus: 1, Number: 1, Speed: SpeedFull, Vendor: 0x1234, Product: 0x5678})
			defer session.Close()
			report := DescriptorReport{Device: session.Device, DeviceDescriptor: "120100020000000834127856000101020001", ConfigurationDescriptor: test.config}
			bridge, err := NewDeviceBridge(session, report)
			if err != nil {
				t.Fatal(err)
			}
			if got := bridge.IsPersistentInterruptInput(test.address); got != test.want {
				t.Fatalf("IsPersistentInterruptInput(0x%02x) = %t, want %t", test.address, got, test.want)
			}
		})
	}
}

func TestPendingInterruptInputDoesNotBlockControlTransfers(t *testing.T) {
	client, peer := net.Pipe()
	device := Device{Path: "/devices/usb1/1-1", BusID: "1-1", Bus: 1, Number: 1, Speed: SpeedFull, Vendor: 0x1234, Product: 0x5678}
	session := newSession(client, device)
	report := DescriptorReport{
		Device:                  device,
		DeviceDescriptor:        "120100020000000834127856000101020001",
		ConfigurationDescriptor: "0902190001010080320904000001ff0000000705810304000a",
	}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	interruptSeen := make(chan struct{})
	serverDone := make(chan error, 1)
	go func() {
		packet, readErr := readTestPacket(peer)
		if readErr == nil {
			readErr = replyTestPacket(peer, packet, retSubmit, 0, nil)
		}
		if readErr == nil {
			_, readErr = readTestPacket(peer) // Keep the interrupt-IN URB pending.
		}
		if readErr == nil {
			close(interruptSeen)
			packet, readErr = readTestPacket(peer)
		}
		if readErr == nil {
			readErr = replyTestPacket(peer, packet, retSubmit, 0, []byte{1})
		}
		serverDone <- readErr
	}()
	if _, err := bridge.ControlDetailed(context.Background(), [8]byte{0, 9, 1, 0, 0, 0, 0, 0}, nil); err != nil {
		t.Fatalf("SET_CONFIGURATION failed: %v", err)
	}
	interruptDone := make(chan error, 1)
	go func() {
		_, transferErr := bridge.TransferDetailed(context.Background(), 0x81, nil, 4)
		interruptDone <- transferErr
	}()
	select {
	case <-interruptSeen:
	case <-time.After(2 * time.Second):
		t.Fatal("interrupt-IN request did not reach the server")
	}
	controlDone := make(chan error, 1)
	go func() {
		_, controlErr := bridge.ControlDetailed(context.Background(), [8]byte{0x80, 8, 0, 0, 0, 0, 1, 0}, nil)
		controlDone <- controlErr
	}()
	select {
	case err := <-controlDone:
		if err != nil {
			t.Fatalf("GET_CONFIGURATION failed while interrupt-IN was pending: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("pending interrupt-IN request blocked an EP0 control transfer")
	}
	_ = session.Close()
	_ = peer.Close()
	if err := <-serverDone; err != nil && !errors.Is(err, net.ErrClosed) {
		t.Fatalf("fake USB/IP peer: %v", err)
	}
	if err := <-interruptDone; !errors.Is(err, ErrSessionClosed) {
		t.Fatalf("pending interrupt-IN transfer ended with %v, want closed session", err)
	}
}

func TestCancelledSetConfigurationCanBeRetriedDuringEnumeration(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	session := newSession(client, Device{Path: "/devices/usb1/1-1", BusID: "1-1", Bus: 1, Number: 1, Speed: SpeedFull, Vendor: 0x1234, Product: 0x5678})
	defer session.Close()
	report := DescriptorReport{
		Device:                  session.Device,
		DeviceDescriptor:        "120100020000000834127856000100000001",
		ConfigurationDescriptor: "0902190001010080320904000001ff00000007058102400000",
	}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	serverDone := make(chan error, 1)
	cancellationAcknowledged := make(chan struct{})
	go func() {
		packet, readErr := readTestPacket(peer)
		if readErr == nil && (binary.BigEndian.Uint32(packet[:4]) != cmdSubmit || packet[41] != 9) {
			readErr = errors.New("expected SET_CONFIGURATION submit")
		}
		if readErr != nil {
			serverDone <- readErr
			return
		}
		// macOS pauses EP0 while enumeration is in flight. Cancel this USB/IP
		// request and acknowledge UNLINK as a Linux peer does for a canceled URB.
		cancel()
		unlink, readErr := readTestPacket(peer)
		if readErr == nil && binary.BigEndian.Uint32(unlink[:4]) != cmdUnlink {
			readErr = errors.New("expected UNLINK after canceled SET_CONFIGURATION")
		}
		if readErr == nil {
			var reply [48]byte
			binary.BigEndian.PutUint32(reply[:4], retUnlink)
			copy(reply[4:8], unlink[4:8])
			binary.BigEndian.PutUint32(reply[20:24], ^uint32(103))
			_, readErr = peer.Write(reply[:])
			if readErr == nil {
				close(cancellationAcknowledged)
			}
		}
		if readErr != nil {
			serverDone <- readErr
			return
		}
		retry, readErr := readTestPacket(peer)
		if readErr == nil && (binary.BigEndian.Uint32(retry[:4]) != cmdSubmit || retry[41] != 9) {
			readErr = errors.New("expected retried SET_CONFIGURATION submit")
		}
		if readErr == nil {
			readErr = replyTestPacket(peer, retry, retSubmit, 0, nil)
		}
		serverDone <- readErr
	}()
	setup := [8]byte{0x00, 9, 1, 0, 0, 0, 0, 0}
	_, err = bridge.ControlDetailed(ctx, setup, nil)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("expected transient EP0 cancellation, got %v", err)
	}
	if got := bridge.ConfigurationError(); got != nil {
		t.Fatalf("transient EP0 cancellation was latched as permanent: %v", got)
	}
	if bridge.Configured() {
		t.Fatal("bridge became configured after canceled request")
	}
	select {
	case <-cancellationAcknowledged:
	case serverErr := <-serverDone:
		t.Fatalf("fake peer failed before acknowledging cancellation: %v", serverErr)
	case <-time.After(2 * time.Second):
		t.Fatal("fake peer did not acknowledge cancellation")
	}
	if _, err = bridge.ControlDetailed(context.Background(), setup, nil); err != nil {
		t.Fatalf("SET_CONFIGURATION retry failed: %v", err)
	}
	if !bridge.Configured() {
		t.Fatal("successful SET_CONFIGURATION retry did not configure bridge")
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}

func TestCloseReleasesPendingTransfers(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	results := make(chan error, 2)
	for i := 0; i < 2; i++ {
		go func() { _, err := s.Transfer(ctx, 2, true, [8]byte{}, nil, 1); results <- err }()
	}
	for i := 0; i < 2; i++ {
		if _, err := readTestPacket(peer); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if err := <-results; !errors.Is(err, ErrSessionClosed) {
			t.Fatalf("pending request not closed: %v", err)
		}
	}
	// Shutdown is idempotent and a closed session cannot acquire new work.
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Transfer(ctx, 2, true, [8]byte{}, nil, 1); !errors.Is(err, ErrSessionClosed) {
		t.Fatalf("closed session reused: %v", err)
	}
}

func TestShortOUTCompletion(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	s := newSession(client, Device{Bus: 1, Number: 1})
	defer s.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() {
		for i := 0; i < 2; i++ {
			packet, err := readTestPacket(peer)
			if err != nil {
				done <- err
				return
			}
			var out [3]byte
			if _, err = io.ReadFull(peer, out[:]); err != nil {
				done <- err
				return
			}
			if err = replyTestPacket(peer, packet, retSubmit, 0, nil); err != nil {
				done <- err
				return
			}
		}
		done <- nil
	}()
	result, err := s.TransferDetailed(ctx, 1, false, [8]byte{}, []byte{1, 2, 3}, 3)
	if err != nil || result.ActualLength != 0 {
		t.Fatalf("short OUT length lost: %+v %v", result, err)
	}
	if _, err := s.Transfer(ctx, 1, false, [8]byte{}, []byte{1, 2, 3}, 3); !errors.Is(err, io.ErrShortWrite) {
		t.Fatalf("short OUT reported success: %v", err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}
