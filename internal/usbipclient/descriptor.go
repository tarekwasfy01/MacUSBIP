// Copyright (c) 2026 Tarek Wasfy. All rights reserved.
package usbipclient

import (
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"time"
	"unicode/utf16"
)

// DescriptorReport reads standard descriptors without setting configuration,
// modifying line state, or registering a device in the local operating system.
type DescriptorReport struct {
	Device                  Device `json:"device"`
	DeviceDescriptor        string `json:"deviceDescriptorHex"`
	ConfigurationDescriptor string `json:"configurationDescriptorHex"`
	InterfaceCount          int    `json:"interfaceCount"`
	EndpointCount           int    `json:"endpointCount"`
	ManufacturerName        string `json:"manufacturerName,omitempty"`
	ProductName             string `json:"productName,omitempty"`
	MassStorageFallback     string `json:"massStorageFallback,omitempty"`
}

func (s *Session) Inspect(ctx context.Context) (DescriptorReport, error) {
	r := DescriptorReport{Device: s.Device}
	read := func(name string, kind byte, length uint16) ([]byte, error) {
		setup := [8]byte{0x80, 6, 0, kind, 0, 0, byte(length), byte(length >> 8)}
		for attempt := 0; attempt < 4; attempt++ {
			data, err := s.Transfer(ctx, 0, true, setup, nil, uint32(length))
			if err == nil {
				return data, nil
			}
			var transferError *USBTransferError
			transientBusy := errors.As(err, &transferError) && transferError.Status == -16
			if !transientBusy || attempt == 3 {
				return nil, fmt.Errorf("read %s (GET_DESCRIPTOR type=%d length=%d): %w", name, kind, length, err)
			}
			// GET_DESCRIPTOR is idempotent. A host can briefly report EBUSY while
			// it seizes the interface from the local class driver; retry only this
			// safe enumeration read, with a bounded delay, before failing Attach.
			timer := time.NewTimer(time.Duration(100*(1<<attempt)) * time.Millisecond)
			select {
			case <-timer.C:
			case <-ctx.Done():
				if !timer.Stop() {
					select {
					case <-timer.C:
					default:
					}
				}
				return nil, fmt.Errorf("read %s (GET_DESCRIPTOR type=%d length=%d): %w", name, kind, length, ctx.Err())
			}
		}
		return nil, fmt.Errorf("read %s (GET_DESCRIPTOR type=%d length=%d): retries exhausted", name, kind, length)
	}
	prefix, err := read("device descriptor prefix", 1, 8)
	if err != nil {
		return r, err
	}
	if len(prefix) != 8 || prefix[0] != 18 || prefix[1] != 1 {
		return r, fmt.Errorf("invalid USB device descriptor prefix")
	}
	device, err := read("device descriptor", 1, 18)
	if err != nil {
		return r, err
	}
	if len(device) != 18 || device[0] != 18 || device[1] != 1 {
		return r, fmt.Errorf("invalid USB device descriptor")
	}
	if binary.LittleEndian.Uint16(device[8:10]) != s.Device.Vendor || binary.LittleEndian.Uint16(device[10:12]) != s.Device.Product {
		return r, fmt.Errorf("descriptor identity differs from imported device")
	}
	r.DeviceDescriptor = hex.EncodeToString(device)
	// USB/IP's DEVLIST contains IDs and interface classes but omits USB string
	// descriptors. Read those strings during this explicit inspection so the GUI
	// can show the device's real manufacturer/model when the device provides them.
	// String descriptors are optional; devices that stall these requests remain
	// inspectable and attachable with the VID:PID/type fallback.
	if len(device) >= 17 {
		if language, languageErr := s.usbStringDescriptor(ctx, 0, 0); languageErr == nil && len(language) >= 4 {
			languageID := binary.LittleEndian.Uint16(language[2:4])
			if value, readErr := s.readUSBStringDescriptor(ctx, device[14], languageID); readErr == nil {
				r.ManufacturerName = value
			}
			if value, readErr := s.readUSBStringDescriptor(ctx, device[15], languageID); readErr == nil {
				r.ProductName = value
			}
		}
	}
	header, err := read("configuration header", 2, 9)
	if err != nil {
		return r, err
	}
	if len(header) != 9 || header[0] != 9 || header[1] != 2 {
		return r, fmt.Errorf("invalid configuration header")
	}
	length := binary.LittleEndian.Uint16(header[2:4])
	if length < 9 {
		return r, fmt.Errorf("invalid configuration total length")
	}
	config, err := read("configuration", 2, length)
	if err != nil {
		return r, err
	}
	if len(config) != int(length) || config[0] != 9 || config[1] != 2 || binary.LittleEndian.Uint16(config[2:4]) != length {
		return r, fmt.Errorf("truncated or inconsistent configuration")
	}
	config, uasFallback, err := preferBOTAlternate(config)
	if err != nil {
		return r, fmt.Errorf("prepare mass-storage configuration: %w", err)
	}
	if uasFallback {
		r.MassStorageFallback = "UAS alternate setting hidden; using device BOT alternate setting"
	}
	for offset := 0; offset < len(config); {
		if len(config)-offset < 2 {
			return r, fmt.Errorf("truncated descriptor at %d", offset)
		}
		size := int(config[offset])
		if size < 2 || size > len(config)-offset {
			return r, fmt.Errorf("invalid descriptor length at %d", offset)
		}
		switch config[offset+1] {
		case 4:
			if size < 9 {
				return r, fmt.Errorf("short interface descriptor")
			}
			r.InterfaceCount++
		case 5:
			if size < 7 {
				return r, fmt.Errorf("short endpoint descriptor")
			}
			r.EndpointCount++
		}
		offset += size
	}
	r.ConfigurationDescriptor = hex.EncodeToString(config)
	return r, nil
}

func (s *Session) readUSBStringDescriptor(ctx context.Context, index byte, languageID uint16) (string, error) {
	data, err := s.usbStringDescriptor(ctx, index, languageID)
	if err != nil {
		return "", err
	}
	if len(data) < 2 || data[1] != 3 || data[0] < 2 || int(data[0]) > len(data) || data[0]%2 != 0 {
		return "", fmt.Errorf("invalid USB string descriptor %d", index)
	}
	units := make([]uint16, (int(data[0])-2)/2)
	for i := range units {
		units[i] = binary.LittleEndian.Uint16(data[2+i*2 : 4+i*2])
	}
	return string(utf16.Decode(units)), nil
}

func (s *Session) usbStringDescriptor(ctx context.Context, index byte, languageID uint16) ([]byte, error) {
	if index == 0 && languageID != 0 {
		return nil, fmt.Errorf("language descriptor must use language ID zero")
	}
	setup := [8]byte{0x80, 6, index, 3, byte(languageID), byte(languageID >> 8), 0xff, 0}
	data, err := s.Transfer(ctx, 0, true, setup, nil, 255)
	if err != nil {
		return nil, err
	}
	return data, nil
}
