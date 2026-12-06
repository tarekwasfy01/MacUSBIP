// Copyright (c) 2026 Tarek Wasfy. All rights reserved.
package usbipclient

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"sync"
)

// DeviceBridge routes endpoint addresses to an imported USB/IP session. It does
// not publish a native device. Control configuration changes serialize against
// active transfers; ordinary endpoint requests can complete concurrently.
type DeviceBridge struct {
	session    *Session
	plan       AttachmentPlan
	mu         sync.RWMutex
	configured bool
	configErr  error
	address    uint8
	alternates map[uint8]uint8
}

func NewDeviceBridge(session *Session, report DescriptorReport) (*DeviceBridge, error) {
	if session == nil {
		return nil, fmt.Errorf("nil USB/IP session")
	}
	if session.Device.BusID != report.Device.BusID || session.Device.Bus != report.Device.Bus || session.Device.Number != report.Device.Number || session.Device.Speed != report.Device.Speed || session.Device.Vendor != report.Device.Vendor || session.Device.Product != report.Device.Product {
		return nil, fmt.Errorf("plan does not belong to imported device")
	}
	plan, err := report.Plan()
	if err != nil {
		return nil, err
	}
	bridge := &DeviceBridge{session: session, plan: plan, alternates: make(map[uint8]uint8)}
	for _, intf := range plan.Interfaces {
		bridge.alternates[intf.Number] = 0
	}
	return bridge, nil
}

// Configured reports whether macOS has successfully selected the imported
// device's nonzero USB configuration. It is safe to poll while control requests
// run on endpoint workers.
func (b *DeviceBridge) Configured() bool {
	b.mu.RLock()
	defer b.mu.RUnlock()
	return b.configured
}

// ConfigurationError reports the most recent failed SET_CONFIGURATION, which
// is the point at which Attach otherwise waits until its broad enumeration timeout.
func (b *DeviceBridge) ConfigurationError() error {
	b.mu.RLock()
	defer b.mu.RUnlock()
	return b.configErr
}

// Control forwards endpoint-zero setup packets. SET_ADDRESS belongs to the
// local virtual bus and must never readdress the already imported remote USB
// device. Configuration is enabled only after successful remote completion.
func (b *DeviceBridge) Control(ctx context.Context, setup [8]byte, data []byte) ([]byte, error) {
	completion, err := b.ControlDetailed(ctx, setup, data)
	if err == nil && setup[0]&0x80 == 0 && completion.ActualLength != uint32(binary.LittleEndian.Uint16(setup[6:8])) {
		err = io.ErrShortWrite
	}
	return completion.Data, err
}

func (b *DeviceBridge) ControlDetailed(ctx context.Context, setup [8]byte, data []byte) (TransferCompletion, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return TransferCompletion{}, err
	}
	length := binary.LittleEndian.Uint16(setup[6:8])
	value := binary.LittleEndian.Uint16(setup[2:4])
	index := binary.LittleEndian.Uint16(setup[4:6])
	in := setup[0]&0x80 != 0
	if (in && len(data) != 0) || (!in && len(data) != int(length)) {
		return TransferCompletion{}, fmt.Errorf("control payload does not match setup")
	}
	standard := setup[0]&0x60 == 0
	if standard && setup[1] == 5 {
		if setup[0] != 0 || value > 127 || index != 0 || length != 0 || b.configured {
			return TransferCompletion{}, fmt.Errorf("invalid SET_ADDRESS")
		}
		b.address = uint8(value)
		return TransferCompletion{}, nil
	}
	setConfig := standard && setup[1] == 9
	if setConfig && (setup[0] != 0 || index != 0 || length != 0 || (value != 0 && value != uint16(b.plan.Configuration))) {
		return TransferCompletion{}, fmt.Errorf("unsupported SET_CONFIGURATION")
	}
	setInterface := standard && setup[1] == 11
	if setInterface {
		if setup[0] != 0x01 || length != 0 || index > 255 || !b.configured {
			return TransferCompletion{}, fmt.Errorf("unsupported SET_INTERFACE")
		}
		knownAlternate := false
		for _, intf := range b.plan.Interfaces {
			if uint16(intf.Number) == index && uint16(intf.AlternateSetting) == value {
				knownAlternate = true
				break
			}
		}
		if !knownAlternate {
			return TransferCompletion{}, fmt.Errorf("SET_INTERFACE targets an unknown alternate setting")
		}
	}
	result, err := b.session.TransferDetailed(ctx, 0, in, setup, data, uint32(length))
	if err != nil && !b.configured && !errors.Is(err, context.Canceled) {
		// Any endpoint-zero failure during enumeration can strand the native
		// controller before SET_CONFIGURATION. Preserve real USB/protocol failures
		// for Attach readiness, but do not latch context cancellation: macOS can
		// pause EP0 during enumeration, cancel the in-flight SET_CONFIGURATION,
		// and retry the still-current HCI stage after the pause is acknowledged.
		b.configErr = err
	}
	if err == nil {
		if setConfig {
			b.configured = value != 0
			for interfaceNumber := range b.alternates {
				b.alternates[interfaceNumber] = 0
			}
		}
		if !b.configured {
			b.configErr = nil
		}
		if setInterface {
			b.alternates[uint8(index)] = uint8(value)
		}
	}
	if setConfig && os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
		fmt.Fprintf(os.Stderr, "VCOM USB/IP SET_CONFIGURATION value=%d err=%v configured=%t\n", value, err, b.configured)
	}
	return result, err
}

// Transfer uses the USB endpoint address (including bit 7 for IN), while the
// USB/IP wire carries the endpoint number and direction in separate fields.
func (b *DeviceBridge) Transfer(ctx context.Context, address uint8, data []byte, length uint32) ([]byte, error) {
	completion, err := b.TransferDetailed(ctx, address, data, length)
	if err == nil && address&0x80 == 0 && completion.ActualLength != length {
		err = io.ErrShortWrite
	}
	return completion.Data, err
}

func (b *DeviceBridge) TransferDetailed(ctx context.Context, address uint8, data []byte, length uint32) (TransferCompletion, error) {
	b.mu.RLock()
	if !b.configured {
		b.mu.RUnlock()
		if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
			fmt.Fprintf(os.Stderr, "VCOM USB/IP transfer rejected: not configured endpoint=0x%02x\n", address)
		}
		return TransferCompletion{}, fmt.Errorf("device is not configured")
	}
	var selected *EndpointPlan
	for _, ep := range b.plan.Endpoints {
		if ep.Address != address || b.alternates[ep.Interface] != ep.AlternateSetting {
			continue
		}
		in := address&0x80 != 0
		if in && len(data) != 0 || !in && uint32(len(data)) != length {
			b.mu.RUnlock()
			return TransferCompletion{}, fmt.Errorf("endpoint payload does not match direction/length")
		}
		selected = &ep
		break
	}
	b.mu.RUnlock()
	if selected == nil {
		return TransferCompletion{}, fmt.Errorf("endpoint 0x%02x is not in the active configuration", address)
	}
	// Do not hold the bridge state lock while waiting for USB/IP. Interrupt-IN
	// requests can remain pending indefinitely while a HID device is idle; an
	// EP0 control request must still be able to acquire the write lock.
	in := address&0x80 != 0
	if selected.TransferType == "isochronous" {
		return b.transferIsochronous(ctx, *selected, address, data, length, 0)
	}
	if selected.TransferType == "interrupt" {
		return b.session.TransferDetailedWithInterval(ctx, uint32(address&0xf), in, [8]byte{}, data, length, selected.USBIPInterval)
	}
	return b.session.TransferDetailed(ctx, uint32(address&0xf), in, [8]byte{}, data, length)
}

// IsPersistentInterruptInput reports whether an endpoint is an interrupt-IN
// endpoint whose host-controller read is expected to remain pending until the
// device produces data. HID devices commonly have no report to send while idle.
func (b *DeviceBridge) IsPersistentInterruptInput(address uint8) bool {
	b.mu.RLock()
	defer b.mu.RUnlock()
	for _, ep := range b.plan.Endpoints {
		if ep.Address == address && ep.TransferType == "interrupt" && address&0x80 != 0 &&
			b.alternates[ep.Interface] == ep.AlternateSetting {
			return true
		}
	}
	return false
}

// TransferIsochronousDetailed forwards one native isochronous service
// opportunity, preserving the frame number supplied by the host controller.
func (b *DeviceBridge) TransferIsochronousDetailed(ctx context.Context, address uint8, data []byte, length, startFrame uint32) (TransferCompletion, error) {
	b.mu.RLock()
	if !b.configured {
		b.mu.RUnlock()
		return TransferCompletion{}, fmt.Errorf("device is not configured")
	}
	for _, ep := range b.plan.Endpoints {
		if ep.Address == address && b.alternates[ep.Interface] == ep.AlternateSetting {
			if ep.TransferType != "isochronous" {
				b.mu.RUnlock()
				return TransferCompletion{}, fmt.Errorf("endpoint is not isochronous")
			}
			if (address&0x80 != 0 && len(data) != 0) || (address&0x80 == 0 && uint32(len(data)) != length) {
				b.mu.RUnlock()
				return TransferCompletion{}, fmt.Errorf("endpoint payload does not match direction/length")
			}
			b.mu.RUnlock()
			return b.transferIsochronous(ctx, ep, address, data, length, startFrame)
		}
	}
	b.mu.RUnlock()
	return TransferCompletion{}, fmt.Errorf("endpoint 0x%02x is not in the active configuration", address)
}

func (b *DeviceBridge) transferIsochronous(ctx context.Context, ep EndpointPlan, address uint8, data []byte, length, startFrame uint32) (TransferCompletion, error) {
	if length == 0 {
		return TransferCompletion{}, fmt.Errorf("zero-length isochronous transfer")
	}
	packet := IsoPacket{Offset: 0, Length: length}
	return b.session.IsochronousTransferDetailed(ctx, uint32(address&0xf), address&0x80 != 0,
		data, length, startFrame, ep.USBIPInterval, []IsoPacket{packet})
}
