//go:build darwin && cgo

// Copyright (c) 2026 Tarek Wasfy. All rights reserved.
package machost

/*
#cgo CFLAGS: -fblocks
#cgo LDFLAGS: -framework Foundation -framework IOKit -framework IOUSBHost
#include "host.h"
#include "queue_native.h"
#include <stdlib.h>
#define VCOM_ENDPOINT_DESTROY_COMMAND 0x29
#define VCOM_ENDPOINT_PAUSE_COMMAND 0x2b
#define VCOM_DEVICE_START_COMMAND 0x22
#define VCOM_DEVICE_PAUSE_COMMAND 0x23
*/
import "C"
import (
	"context"
	"encoding/hex"
	"fmt"
	"os"
	"runtime/cgo"
	"sync"
	"time"
	"unsafe"
	"github.com/tarekwasfy01/MacUSBIP/internal/usbipclient"
)

type nativeRuntimeWorker interface {
	Doorbell()
	Pause() <-chan struct{}
	Resume()
	Close()
	Done() <-chan struct{}
}

// endpointResponseOrder preserves command arrival order when native responses
// are asynchronous. Different endpoints may still complete independently.
type endpointResponseOrder struct {
	mu    sync.Mutex
	tails map[uint8]chan struct{}
}

func (o *endpointResponseOrder) enqueue(endpoint uint8) (<-chan struct{}, func()) {
	o.mu.Lock()
	if o.tails == nil {
		o.tails = make(map[uint8]chan struct{})
	}
	previous := o.tails[endpoint]
	current := make(chan struct{})
	o.tails[endpoint] = current
	o.mu.Unlock()

	var once sync.Once
	release := func() {
		once.Do(func() {
			o.mu.Lock()
			if o.tails[endpoint] == current {
				delete(o.tails, endpoint)
			}
			o.mu.Unlock()
			close(current)
		})
	}
	return previous, release
}

type runtimeState struct {
	mu               sync.Mutex
	native           unsafe.Pointer
	registry         unsafe.Pointer
	rootPort         uint8
	bridge           *usbipclient.DeviceBridge
	configured       func() bool
	readinessError   func() error
	workers          map[uint8]nativeRuntimeWorker
	generations      map[uint8]uint64
	retired          []nativeRuntimeWorker
	pendingCommands  map[uint8]uint32
	pauseResponses   endpointResponseOrder
	pendingDevice    bool
	devicePaused     bool
	deviceTransition bool
	pending          int
	cond             *sync.Cond
	closed           bool
	stopped          bool
	events           chan RuntimeEvent
	deviceReady      chan struct{}
	deviceReadyOnce  sync.Once
	endpointChanged  chan struct{}
	requiredEndpoint []uint8
	createdEndpoint  map[uint8]bool
	activeEndpoint   map[uint8]bool
	endpointSettle   time.Duration
}

type preparedImportedDevice struct {
	busID   string
	session *usbipclient.Session
	report  usbipclient.DescriptorReport
	device  []byte
	config  []byte
	state   *runtimeState
	handle  cgo.Handle
}

// RuntimeEvent reports state changes observed from Apple's native controller
// command path. Endpoint zero is meaningful for endpoint-created events.
type RuntimeEvent struct {
	Type     string `json:"type"`
	Endpoint uint8  `json:"endpoint"`
	Command  uint8  `json:"command,omitempty"`
	Status   uint8  `json:"status,omitempty"`
}

func (s *runtimeState) dispatch(fn func()) {
	s.queueTask(fn)
}

func (s *runtimeState) queueTask(fn func()) bool {
	s.mu.Lock()
	native, stopped := s.native, s.stopped
	s.mu.Unlock()
	if native == nil || stopped {
		return false
	}
	handle := cgo.NewHandle(fn)
	if C.vcom_host_runtime_dispatch(native, C.uintptr_t(handle)) != 0 {
		handle.Delete()
		return false
	}
	return true
}

func (s *runtimeState) endpointReady(endpoint uint8, generation uint64) {
	endpointBecameActive := false
	s.mu.Lock()
	if s.closed || s.stopped || s.native == nil || s.registry == nil || s.pendingCommands[endpoint] != 0 || s.devicePaused || s.deviceTransition {
		s.mu.Unlock()
		return
	}
	worker := s.workers[endpoint]
	var old nativeRuntimeWorker
	if worker != nil {
		select {
		case <-worker.Done():
			old = worker
			s.retired = append(s.retired, old)
			worker = nil
		default:
		}
	}
	if worker != nil && s.generations[endpoint] != generation {
		old = worker
		s.retired = append(s.retired, old)
		worker = nil
	}
	if worker == nil {
		source := objcNormalSource{registry: s.registry, endpoint: endpoint, generation: generation}
		if endpoint == 0 {
			queue := &nativeStageQueue{source: source, endpoint: endpoint}
			var err error
			worker, err = NewNativeControlEndpointWorker(s.bridge, queue, s.dispatch)
			if err != nil {
				s.mu.Unlock()
				if old != nil {
					old.Close()
				}
				return
			}
		} else {
			queue := &nativeNormalQueue{source: source, endpoint: endpoint}
			var err error
			worker, err = NewNativeEndpointWorker(endpoint, s.bridge, queue, s.dispatch)
			if err != nil {
				s.mu.Unlock()
				if old != nil {
					old.Close()
				}
				return
			}
		}
		s.workers[endpoint] = worker
		s.generations[endpoint] = generation
	}
	s.mu.Unlock()
	if old != nil {
		old.Close()
	}
	if resume, ok := worker.(interface{ Resume() }); ok {
		resume.Resume()
	}
	worker.Doorbell()
	// EndpointCreate only means the controller accepted a descriptor. A data
	// endpoint becomes useful after macOS activates its transfer queue and the
	// USB/IP worker is running. Use that stronger milestone for Attach readiness.
	if endpoint != 0 {
		s.mu.Lock()
		if !s.closed && !s.stopped && s.generations[endpoint] == generation && s.workers[endpoint] == worker {
			if !s.activeEndpoint[endpoint] {
				s.activeEndpoint[endpoint] = true
				endpointBecameActive = true
			}
		}
		s.mu.Unlock()
		if endpointBecameActive {
			select {
			case s.endpointChanged <- struct{}{}:
			default:
			}
		}
	}
}

func (s *runtimeState) endpointCommand(endpoint uint8, generation uint64, control, data0 uint32, data1 uint64) bool {
	typeCode := control & 0x3f
	s.mu.Lock()
	worker := s.workers[endpoint]
	if s.closed || s.stopped || worker == nil || s.generations[endpoint] != generation {
		s.mu.Unlock()
		return false
	}
	if typeCode != uint32(C.VCOM_ENDPOINT_PAUSE_COMMAND) && typeCode != uint32(C.VCOM_ENDPOINT_DESTROY_COMMAND) {
		s.mu.Unlock()
		return false
	}
	// macOS may issue more than one Pause for an endpoint before the first
	// quiesce finishes. Each command needs its own response; rejecting the
	// duplicate synchronously races the first cancellation and can trigger a
	// USBHostCI protocol exception. The worker coalesces pause waiters.
	if s.pendingCommands[endpoint] != 0 && typeCode != uint32(C.VCOM_ENDPOINT_PAUSE_COMMAND) {
		s.mu.Unlock()
		return false
	}
	var previousPause <-chan struct{}
	releasePauseTail := func() {}
	if typeCode == uint32(C.VCOM_ENDPOINT_PAUSE_COMMAND) {
		// A paused endpoint no longer proves that macOS has an active data path.
		delete(s.activeEndpoint, endpoint)
		previousPause, releasePauseTail = s.pauseResponses.enqueue(endpoint)
	}
	if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
		fmt.Fprintf(os.Stderr, "VCOM_ENDPOINT_COMMAND_ACCEPT endpoint=0x%02x type=%d generation=%d pending=%d queued_after_pause=%t\n",
			endpoint, typeCode, generation, s.pendingCommands[endpoint], previousPause != nil)
	}
	s.pending++
	s.pendingCommands[endpoint]++
	s.mu.Unlock()

	finish := func(destroy bool) {
		go func() {
			if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
				fmt.Fprintf(os.Stderr, "VCOM_ENDPOINT_COMMAND_WAIT endpoint=0x%02x type=%d destroy=%t\n", endpoint, typeCode, destroy)
			}
			if destroy {
				worker.Close()
				<-worker.Done()
			} else if previousPause != nil {
				// The state-machine commands were received on the serial HCI queue.
				// Preserve that same order when their asynchronous responses return.
				<-previousPause
				<-worker.Pause()
			} else {
				<-worker.Pause()
			}
			if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
				fmt.Fprintf(os.Stderr, "VCOM_ENDPOINT_COMMAND_QUIESCED endpoint=0x%02x type=%d\n", endpoint, typeCode)
			}
			queued := s.queueTask(func() {
				defer s.endPending(endpoint)
				defer releasePauseTail()
				s.mu.Lock()
				native, closing := s.native, s.closed || s.stopped
				s.mu.Unlock()
				if native == nil || closing {
					return
				}
				result := C.vcom_host_runtime_respond_endpoint_command(native, C.uint8_t(s.rootPort), C.uint8_t(endpoint), C.uint64_t(generation),
					C.uint32_t(control), C.uint32_t(data0), C.uint64_t(data1))
				if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
					fmt.Fprintf(os.Stderr, "VCOM_ENDPOINT_COMMAND_RESPONSE endpoint=0x%02x type=%d result=%d\n", endpoint, typeCode, int(result))
				}
				if result != 0 {
					if !destroy {
						worker.Resume()
					}
					return
				}
				if destroy {
					s.mu.Lock()
					if s.workers[endpoint] == worker {
						delete(s.workers, endpoint)
						delete(s.generations, endpoint)
					}
					s.mu.Unlock()
				}
			})
			if !queued {
				s.endPending(endpoint)
				releasePauseTail()
				if !destroy {
					worker.Resume()
				}
			}
		}()
	}
	finish(typeCode == uint32(C.VCOM_ENDPOINT_DESTROY_COMMAND))
	return true
}

func (s *runtimeState) endPending(endpoint uint8) {
	s.mu.Lock()
	s.pending--
	if s.pendingCommands[endpoint] > 1 {
		s.pendingCommands[endpoint]--
	} else {
		delete(s.pendingCommands, endpoint)
	}
	if s.cond != nil {
		s.cond.Broadcast()
	}
	s.mu.Unlock()
}

// deviceCommand quiesces every current endpoint before acknowledging DevicePause.
// DeviceStart is acknowledged on the controller queue, then active endpoints
// are re-announced so a doorbell observed during the paused transition is not lost.
func (s *runtimeState) deviceCommand(control, data0 uint32, data1 uint64) bool {
	typeCode := control & 0x3f
	if typeCode != uint32(C.VCOM_DEVICE_PAUSE_COMMAND) && typeCode != uint32(C.VCOM_DEVICE_START_COMMAND) {
		return false
	}
	s.mu.Lock()
	if s.closed || s.stopped || s.native == nil || s.pendingDevice || s.deviceTransition ||
		(typeCode == uint32(C.VCOM_DEVICE_PAUSE_COMMAND) && s.devicePaused) ||
		(typeCode == uint32(C.VCOM_DEVICE_START_COMMAND) && !s.devicePaused) {
		s.mu.Unlock()
		return false
	}
	s.pending++
	s.pendingDevice = true
	s.deviceTransition = true
	workers := make([]nativeRuntimeWorker, 0, len(s.workers))
	for _, worker := range s.workers {
		workers = append(workers, worker)
	}
	s.mu.Unlock()

	if typeCode == uint32(C.VCOM_DEVICE_PAUSE_COMMAND) {
		waiters := make([]<-chan struct{}, 0, len(workers))
		for _, worker := range workers {
			waiters = append(waiters, worker.Pause())
		}
		go func() {
			for _, waiter := range waiters {
				<-waiter
			}
			queued := s.queueTask(func() {
				defer s.endDevicePending()
				s.mu.Lock()
				native, closing := s.native, s.closed || s.stopped
				s.mu.Unlock()
				if native == nil || closing {
					return
				}
				result := C.vcom_host_runtime_respond_device_command(native, C.uint32_t(control), C.uint32_t(data0), C.uint64_t(data1))
				s.mu.Lock()
				s.devicePaused = result == 0
				s.deviceTransition = false
				s.mu.Unlock()
				if result != 0 {
					for _, worker := range workers {
						worker.Resume()
					}
				}
			})
			if !queued {
				s.endDevicePending()
				s.mu.Lock()
				s.deviceTransition = false
				s.mu.Unlock()
				for _, worker := range workers {
					worker.Resume()
				}
			}
		}()
		return true
	}

	if !s.queueTask(func() {
		defer s.endDevicePending()
		s.mu.Lock()
		native, closing := s.native, s.closed || s.stopped
		// The native response synchronously re-announces active endpoints. Make
		// the state visible before entering Objective-C so those callbacks are
		// accepted instead of dropped as part of the transition.
		if !closing {
			s.devicePaused = false
			s.deviceTransition = false
		}
		s.mu.Unlock()
		if native == nil || closing {
			return
		}
		result := C.vcom_host_runtime_respond_device_command(native, C.uint32_t(control), C.uint32_t(data0), C.uint64_t(data1))
		s.mu.Lock()
		if result != 0 {
			s.devicePaused = true
		}
		s.mu.Unlock()
		if result != 0 {
			return
		}
		for _, worker := range workers {
			worker.Resume()
		}
	}) {
		s.endDevicePending()
		s.mu.Lock()
		s.deviceTransition = false
		s.mu.Unlock()
		return false
	}
	return true
}

func (s *runtimeState) endDevicePending() {
	s.mu.Lock()
	s.pending--
	s.pendingDevice = false
	if s.cond != nil {
		s.cond.Broadcast()
	}
	s.mu.Unlock()
}

//export goVCOMEndpointReady
func goVCOMEndpointReady(handle C.uintptr_t, endpoint C.uint8_t, generation C.uint64_t) {
	defer func() { _ = recover() }()
	state, ok := cgo.Handle(handle).Value().(*runtimeState)
	if ok {
		state.endpointReady(uint8(endpoint), uint64(generation))
	}
}

//export goVCOMEndpointCommand
func goVCOMEndpointCommand(handle C.uintptr_t, endpoint C.uint8_t, generation C.uint64_t,
	control C.uint32_t, data0 C.uint32_t, data1 C.uint64_t) C.int {
	defer func() { _ = recover() }()
	state, ok := cgo.Handle(handle).Value().(*runtimeState)
	if !ok || !state.endpointCommand(uint8(endpoint), uint64(generation), uint32(control), uint32(data0), uint64(data1)) {
		return 0
	}
	return 1
}

//export goVCOMDeviceCommand
func goVCOMDeviceCommand(handle C.uintptr_t, control C.uint32_t, data0 C.uint32_t, data1 C.uint64_t) C.int {
	defer func() { _ = recover() }()
	state, ok := cgo.Handle(handle).Value().(*runtimeState)
	if !ok || !state.deviceCommand(uint32(control), uint32(data0), uint64(data1)) {
		return 0
	}
	return 1
}

//export goVCOMNativeEvent
func goVCOMNativeEvent(handle C.uintptr_t, event C.uint32_t, detail C.uint32_t) {
	defer func() { _ = recover() }()
	state, ok := cgo.Handle(handle).Value().(*runtimeState)
	if !ok || state.events == nil {
		return
	}
	name := ""
	switch uint32(event) {
	case 1:
		name = "device-created"
	case 2:
		name = "endpoint-created"
	case 3:
		name = "endpoint-destroyed"
	case 4:
		name = "device-destroyed"
	case 5:
		name = "command-rejected"
	default:
		return
	}
	item := RuntimeEvent{Type: name}
	if uint32(event) == 1 {
		state.deviceReadyOnce.Do(func() { close(state.deviceReady) })
	}
	if uint32(event) == 2 || uint32(event) == 3 {
		item.Endpoint = uint8(detail)
		state.mu.Lock()
		if uint32(event) == 2 {
			state.createdEndpoint[item.Endpoint] = true
		} else {
			delete(state.createdEndpoint, item.Endpoint)
			delete(state.activeEndpoint, item.Endpoint)
		}
		state.mu.Unlock()
		select {
		case state.endpointChanged <- struct{}{}:
		default:
		}
	}
	if uint32(event) == 5 {
		item.Command = uint8(uint32(detail) >> 8)
		item.Status = uint8(detail)
	}
	select {
	case state.events <- item:
	default: // Never block Apple's controller queue on a diagnostic consumer.
	}
}

//export goVCOMRunDispatch
func goVCOMRunDispatch(handle C.uintptr_t) {
	defer func() { _ = recover() }()
	h := cgo.Handle(handle)
	fn, ok := h.Value().(func())
	h.Delete()
	if ok {
		fn()
	}
}

// Runtime owns the imported USB/IP session, native virtual host controller,
// and endpoint workers. Controller callbacks are serialized on Apple's queue;
// USB/IP requests run on worker goroutines.
type Runtime struct {
	mu      sync.Mutex
	native  unsafe.Pointer
	state   *runtimeState
	handle  cgo.Handle
	session *usbipclient.Session
	owner   *runtimeOwner
	closed  bool
}

type runtimeOwner struct {
	mu       sync.Mutex
	native   unsafe.Pointer
	runtimes []*Runtime
	closed   bool
}

// WaitForDeviceReady blocks until macOS creates and configures the device,
// creates at least one non-control endpoint, and then leaves endpoint creation
// quiet briefly, indicating the device's initial class-driver binding settled.
func (r *Runtime) WaitForDeviceReady(ctx context.Context) error {
	if r == nil || r.state == nil || r.state.deviceReady == nil || r.state.endpointChanged == nil {
		return fmt.Errorf("runtime is not initialized")
	}
	select {
	case <-r.state.deviceReady:
	case <-ctx.Done():
		return ctx.Err()
	}
	if r.state.configured == nil {
		return fmt.Errorf("runtime has no USB/IP device bridge")
	}
	configured := time.NewTicker(10 * time.Millisecond)
	defer configured.Stop()
	for !r.state.configured() {
		if r.state.readinessError != nil {
			if err := r.state.readinessError(); err != nil {
				return fmt.Errorf("device configuration failed: %w", err)
			}
		}
		select {
		case <-configured.C:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	if len(r.state.requiredEndpoint) == 0 {
		return nil
	}
	for {
		r.state.mu.Lock()
		ready := false
		for _, endpoint := range r.state.requiredEndpoint {
			if endpoint != 0 && r.state.activeEndpoint[endpoint] {
				ready = true
				break
			}
		}
		r.state.mu.Unlock()
		if ready {
			break
		}
		select {
		case <-r.state.endpointChanged:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	settle := r.state.endpointSettle
	if settle <= 0 {
		settle = 1500 * time.Millisecond
	}
	timer := time.NewTimer(settle)
	defer timer.Stop()
	for {
		select {
		case <-r.state.endpointChanged:
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			timer.Reset(settle)
		case <-timer.C:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

// waitForImportedDevicesReady keeps Attach transactional: if any imported device
// fails enumeration, the caller tears down the whole shared controller/session set.
func waitForImportedDevicesReady(ctx context.Context, runtimes []*Runtime, busIDs []string, rollback func() error) error {
	if len(runtimes) != len(busIDs) || len(runtimes) == 0 {
		return fmt.Errorf("invalid imported device readiness set")
	}
	ready := make(chan error, len(runtimes))
	for index, runtime := range runtimes {
		go func(index int, runtime *Runtime) {
			err := runtime.WaitForDeviceReady(ctx)
			if err != nil {
				err = fmt.Errorf("%s: %w", busIDs[index], err)
			}
			ready <- err
		}(index, runtime)
	}
	for range runtimes {
		if err := <-ready; err != nil {
			if rollbackErr := rollback(); rollbackErr != nil {
				return fmt.Errorf("USB/IP attach did not complete enumeration: %w (rollback failed: %v)", err, rollbackErr)
			}
			return fmt.Errorf("USB/IP attach did not complete enumeration: %w", err)
		}
	}
	return nil
}

func StartImportedDevice(ctx context.Context, server, busID string) (*Runtime, usbipclient.DescriptorReport, error) {
	runtimes, reports, err := StartImportedDevices(ctx, server, []string{busID})
	if err != nil {
		return nil, usbipclient.DescriptorReport{}, err
	}
	return runtimes[0], reports[0], nil
}

// StartImportedDevices imports one or more USB/IP buses behind a single
// IOUSBHostControllerInterface, assigning one synthetic root port per bus.
func StartImportedDevices(ctx context.Context, server string, busIDs []string) ([]*Runtime, []usbipclient.DescriptorReport, error) {
	if len(busIDs) == 0 || len(busIDs) > 15 {
		return nil, nil, fmt.Errorf("attach requires between 1 and 15 USB/IP bus IDs")
	}
	prepared := make([]*preparedImportedDevice, 0, len(busIDs))
	cleanupPrepared := func() {
		for _, item := range prepared {
			if item.handle != 0 {
				item.handle.Delete()
			}
			if item.session != nil {
				_ = item.session.Close()
			}
		}
	}
	for index, busID := range busIDs {
		session, err := usbipclient.Import(ctx, server, busID)
		if err != nil {
			cleanupPrepared()
			return nil, nil, fmt.Errorf("device %s on %s: USB/IP import: %w", busID, server, err)
		}
		report, err := session.Inspect(ctx)
		if err != nil {
			_ = session.Close()
			cleanupPrepared()
			return nil, nil, fmt.Errorf("device %s on %s: remote USB descriptor read: %w", busID, server, err)
		}
		plan, err := report.Plan()
		if err != nil {
			_ = session.Close()
			cleanupPrepared()
			return nil, nil, err
		}
		bridge, err := usbipclient.NewDeviceBridge(session, report)
		if err != nil {
			_ = session.Close()
			cleanupPrepared()
			return nil, nil, err
		}
		device, err := hex.DecodeString(report.DeviceDescriptor)
		if err != nil {
			_ = session.Close()
			cleanupPrepared()
			return nil, nil, err
		}
		config, err := hex.DecodeString(report.ConfigurationDescriptor)
		if err != nil {
			_ = session.Close()
			cleanupPrepared()
			return nil, nil, err
		}
		rootPort := uint8(index + 1)
		state := &runtimeState{bridge: bridge, rootPort: rootPort, workers: make(map[uint8]nativeRuntimeWorker),
			generations: make(map[uint8]uint64), pendingCommands: make(map[uint8]uint32),
			events: make(chan RuntimeEvent, 64), endpointChanged: make(chan struct{}, 1),
			createdEndpoint: make(map[uint8]bool), activeEndpoint: make(map[uint8]bool)}
		state.configured = bridge.Configured
		state.readinessError = bridge.ConfigurationError
		for _, endpoint := range plan.Endpoints {
			if endpoint.AlternateSetting == 0 {
				state.requiredEndpoint = append(state.requiredEndpoint, endpoint.Address)
			}
		}
		state.deviceReady = make(chan struct{})
		state.cond = sync.NewCond(&state.mu)
		item := &preparedImportedDevice{busID: busID, session: session, report: report,
			device: device, config: config, state: state}
		item.handle = cgo.NewHandle(state)
		prepared = append(prepared, item)
	}

	runtimes := make([]*Runtime, len(prepared))
	owner := &runtimeOwner{}
	for index, item := range prepared {
		runtimes[index] = &Runtime{state: item.state, handle: item.handle, session: item.session, owner: owner}
	}
	owner.runtimes = runtimes
	first := prepared[0]
	var native unsafe.Pointer
	var errorJSON *C.char
	code := C.vcom_host_runtime_start((*C.uint8_t)(unsafe.Pointer(&first.device[0])), C.size_t(len(first.device)),
		(*C.uint8_t)(unsafe.Pointer(&first.config[0])), C.size_t(len(first.config)),
		C.uint32_t(first.report.Device.Speed), C.uint32_t(len(prepared)),
		C.uintptr_t(first.handle), &native, &errorJSON)
	if code != 0 {
		message := ""
		if errorJSON != nil {
			message = C.GoString(errorJSON)
			C.free(unsafe.Pointer(errorJSON))
		}
		cleanupPrepared()
		return nil, nil, fmt.Errorf("native host start failed (%d): %s", int(code), message)
	}
	if errorJSON != nil {
		C.free(unsafe.Pointer(errorJSON))
	}
	owner.native = native

	for index, item := range prepared {
		if index > 0 {
			var addError *C.char
			code := C.vcom_host_runtime_add_device(native,
				(*C.uint8_t)(unsafe.Pointer(&item.device[0])), C.size_t(len(item.device)),
				(*C.uint8_t)(unsafe.Pointer(&item.config[0])), C.size_t(len(item.config)),
				C.uint32_t(item.report.Device.Speed), C.uint8_t(item.state.rootPort),
				C.uint8_t(item.state.rootPort), C.uintptr_t(item.handle), &addError)
			if code != 0 {
				message := ""
				if addError != nil {
					message = C.GoString(addError)
					C.free(unsafe.Pointer(addError))
				}
				_ = owner.close()
				return nil, nil, fmt.Errorf("native device add failed on root port %d (%d): %s", item.state.rootPort, int(code), message)
			}
			if addError != nil {
				C.free(unsafe.Pointer(addError))
			}
		}
		item.state.mu.Lock()
		item.state.native = native
		item.state.registry = C.vcom_host_runtime_registry_for_port(native, C.uint8_t(item.state.rootPort))
		item.state.mu.Unlock()
		runtimes[index].native = native
	}
	ports := make([]C.uint8_t, len(prepared))
	for index, item := range prepared {
		ports[index] = C.uint8_t(item.state.rootPort)
	}
	if C.vcom_host_runtime_connect_ports(native, &ports[0], C.size_t(len(ports))) != 0 {
		_ = owner.close()
		return nil, nil, fmt.Errorf("could not connect all native root ports")
	}
	// Connecting the synthetic root ports only starts macOS enumeration; it does
	// not mean Attach succeeded. Wait until each device completed SET_CONFIGURATION
	// and macOS created one of its advertised data endpoints. Otherwise callers can
	// report a false success while the first USB/IP transfer is still failing.
	readyBusIDs := make([]string, len(prepared))
	for index, item := range prepared {
		readyBusIDs[index] = item.busID
	}
	if err := waitForImportedDevicesReady(ctx, runtimes, readyBusIDs, owner.close); err != nil {
		return nil, nil, err
	}
	reports := make([]usbipclient.DescriptorReport, len(prepared))
	for index, item := range prepared {
		reports[index] = item.report
	}
	return runtimes, reports, nil
}

func (r *Runtime) Close() error {
	if r == nil {
		return nil
	}
	if r.owner != nil {
		return r.owner.close()
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return nil
	}
	r.closed = true
	s := r.state
	s.mu.Lock()
	s.closed = true
	workers := make([]nativeRuntimeWorker, 0, len(s.workers))
	for _, w := range s.workers {
		workers = append(workers, w)
	}
	workers = append(workers, s.retired...)
	s.mu.Unlock()
	for _, w := range workers {
		w.Close()
	}
	for _, w := range workers {
		<-w.Done()
	}
	s.mu.Lock()
	for s.pending > 0 {
		s.cond.Wait()
	}
	s.mu.Unlock()
	// Stop the USB/IP transport before destroying IOUSBHostControllerInterface.
	// TransferDetailed can leave UNLINK cancellation goroutines behind after a
	// worker is canceled. Closing the session closes its done channel and socket,
	// so those goroutines cannot race native controller teardown.
	var sessionErr error
	if r.session != nil {
		sessionErr = r.session.Close()
		r.session = nil
	}
	if r.native != nil {
		C.vcom_host_runtime_stop(r.native)
		r.native = nil
	}
	s.mu.Lock()
	s.stopped = true
	s.native = nil
	s.registry = nil
	s.mu.Unlock()
	r.handle.Delete()
	close(s.events)
	return sessionErr
}

func (o *runtimeOwner) close() error {
	o.mu.Lock()
	if o.closed {
		o.mu.Unlock()
		return nil
	}
	o.closed = true
	runtimes := append([]*Runtime(nil), o.runtimes...)
	native := o.native
	o.native = nil
	o.mu.Unlock()

	// Detach each synthetic USB device from the controller before shutting the
	// controller down. Destroying a still-connected root port makes macOS reject
	// the queued teardown commands and can leave Detach blocked inside native
	// worker shutdown. Let the controller deliver its device-destroyed callback
	// while the per-device callbacks are still active.
	if native != nil {
		for _, runtime := range runtimes {
			if result := C.vcom_host_runtime_disconnect_port(native, C.uint8_t(runtime.state.rootPort)); result != 0 {
				fmt.Fprintf(os.Stderr, "USBIP_DETACH_PORT_ERROR port=%d result=%d\n", runtime.state.rootPort, int(result))
			}
		}
		deadline := time.Now().Add(2 * time.Second)
		for _, runtime := range runtimes {
			for time.Now().Before(deadline) {
				remaining := time.Until(deadline)
				if remaining <= 0 {
					break
				}
				timer := time.NewTimer(remaining)
				select {
				case event := <-runtime.state.events:
					timer.Stop()
					if event.Type == "device-destroyed" {
						fmt.Fprintf(os.Stderr, "USBIP_DETACH_DEVICE_REMOVED port=%d\n", runtime.state.rootPort)
						goto nextRuntime
					}
				case <-timer.C:
					goto nextRuntime
				}
			}
		nextRuntime:
		}
	}
	fmt.Fprintf(os.Stderr, "USBIP_DETACH_PORTS_QUIESCED\n")

	workers := make([]nativeRuntimeWorker, 0)
	for _, runtime := range runtimes {
		runtime.mu.Lock()
		runtime.closed = true
		state := runtime.state
		state.mu.Lock()
		state.closed = true
		for _, worker := range state.workers {
			workers = append(workers, worker)
		}
		workers = append(workers, state.retired...)
		state.mu.Unlock()
		runtime.mu.Unlock()
	}
	for _, worker := range workers {
		worker.Close()
	}
	fmt.Fprintf(os.Stderr, "USBIP_DETACH_WORKERS_STOP_REQUESTED count=%d\n", len(workers))
	// Close the USB/IP sockets before waiting for native workers to quiesce.
	// Interrupt IN transfers may be waiting in the server and can otherwise keep
	// a worker alive while a normal Detach is waiting for that worker to exit.
	// Closing the sessions cancels every pending transfer and lets the server
	// observe the peer disconnect immediately, releasing its captured USB device.
	var firstErr error
	for _, runtime := range runtimes {
		if runtime.session != nil {
			fmt.Fprintf(os.Stderr, "USBIP_DETACH_SESSION_CLOSE_BEGIN busID=%s\n", runtime.session.Device.BusID)
			if err := runtime.session.Close(); err != nil && firstErr == nil {
				firstErr = err
			}
			runtime.session = nil
			fmt.Fprintf(os.Stderr, "USBIP_DETACH_SESSION_CLOSE_END\n")
		}
	}
	for _, worker := range workers {
		<-worker.Done()
	}
	fmt.Fprintf(os.Stderr, "USBIP_DETACH_WORKERS_STOPPED\n")
	for _, runtime := range runtimes {
		state := runtime.state
		state.mu.Lock()
		for state.pending > 0 {
			state.cond.Wait()
		}
		state.mu.Unlock()
	}
	fmt.Fprintf(os.Stderr, "USBIP_DETACH_PENDING_DRAINED\n")

	if native != nil {
		fmt.Fprintf(os.Stderr, "USBIP_DETACH_NATIVE_STOP_BEGIN\n")
		C.vcom_host_runtime_stop(native)
		fmt.Fprintf(os.Stderr, "USBIP_DETACH_NATIVE_STOP_END\n")
	}
	for _, runtime := range runtimes {
		state := runtime.state
		state.mu.Lock()
		state.stopped = true
		state.native = nil
		state.registry = nil
		state.mu.Unlock()
		runtime.handle.Delete()
		close(state.events)
		runtime.native = nil
	}
	return firstErr
}

// Events yields device and endpoint lifecycle events received from
// IOUSBHostControllerInterface while this runtime is active.
func (r *Runtime) Events() <-chan RuntimeEvent { return r.state.events }
