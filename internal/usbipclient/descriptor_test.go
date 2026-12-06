package usbipclient

import (
	"context"
	"encoding/binary"
	"errors"
	"net"
	"strings"
	"testing"
	"time"
)

func TestInspectReportsFailingDescriptorPhase(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	session := newSession(client, Device{Bus: 20, Number: 1, Vendor: 0x1234, Product: 0x5678})
	defer session.Close()
	serverDone := make(chan error, 1)
	go func() {
		for i := 0; i < 4; i++ {
			request, err := readTestPacket(peer)
			if err != nil {
				serverDone <- err
				return
			}
			if err = replyTestPacket(peer, request, retSubmit, -16, nil); err != nil {
				serverDone <- err
				return
			}
		}
		serverDone <- nil
	}()

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_, err := session.Inspect(ctx)
	var transferError *USBTransferError
	if !errors.As(err, &transferError) || transferError.Status != -16 {
		t.Fatalf("expected wrapped EBUSY transfer error, got %v", err)
	}
	if !strings.Contains(err.Error(), "device descriptor prefix (GET_DESCRIPTOR type=1 length=8)") {
		t.Fatalf("error omitted failed descriptor phase: %v", err)
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}

func TestInspectRetriesTransientBusyOnDescriptorRead(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	device := Device{Bus: 20, Number: 1, Speed: SpeedFull, Vendor: 0x1234, Product: 0x5678}
	session := newSession(client, device)
	defer session.Close()
	deviceDescriptor := []byte{18, 1, 0, 2, 0, 0, 0, 8, 0x34, 0x12, 0x78, 0x56, 0, 1, 1, 2, 0, 1}
	configuration := []byte{9, 2, 9, 0, 0, 1, 0, 0x80, 50}
	serverDone := make(chan error, 1)
	go func() {
		for requestNumber := 0; requestNumber < 8; requestNumber++ {
			request, err := readTestPacket(peer)
			if err != nil {
				serverDone <- err
				return
			}
			setup := request[40:48]
			var payload []byte
			if requestNumber == 0 {
				if setup[1] != 6 || setup[3] != 1 {
					serverDone <- errors.New("first request was not the device descriptor read")
					return
				}
				if err = replyTestPacket(peer, request, retSubmit, -16, nil); err != nil {
					serverDone <- err
					return
				}
				continue
			}
			switch setup[3] {
			case 1:
				if setup[2] == 0 {
					payload = deviceDescriptor
				}
			case 2:
				payload = configuration
			case 3:
				switch setup[2] {
				case 0:
					payload = []byte{4, 3, 0x09, 0x04}
				case 1:
					payload = []byte{10, 3, 'T', 0, 'e', 0, 's', 0, 't', 0}
				case 2:
					payload = []byte{12, 3, 'M', 0, 'o', 0, 'u', 0, 's', 0, 'e', 0}
				default:
					serverDone <- errors.New("unexpected USB string descriptor index")
					return
				}
			default:
				serverDone <- errors.New("unexpected control request")
				return
			}
			if requested := int(binary.LittleEndian.Uint16(setup[6:8])); requested < len(payload) {
				payload = payload[:requested]
			}
			if err = replyTestPacket(peer, request, retSubmit, 0, payload); err != nil {
				serverDone <- err
				return
			}
		}
		serverDone <- nil
	}()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	report, err := session.Inspect(ctx)
	if err != nil {
		t.Fatalf("Inspect did not recover from transient EBUSY: %v", err)
	}
	if report.DeviceDescriptor == "" || report.ConfigurationDescriptor == "" {
		t.Fatalf("Inspect returned incomplete descriptors: %+v", report)
	}
	if report.ManufacturerName != "Test" || report.ProductName != "Mouse" {
		t.Fatalf("Inspect returned unexpected USB string descriptors: %+v", report)
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}
