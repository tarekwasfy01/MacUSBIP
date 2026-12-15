package usbipclient

import (
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"testing"
	"time"
)

// TestAttachFlowAgainstFakeUSBIPServer exercises the network half of Attach:
// devlist, import, descriptor inspection, SET_CONFIGURATION, one endpoint IN
// transfer, and a host-side EBUSY response. Native Apple HCI enumeration is
// covered separately by machost's state-machine tests and needs real IOKit.
func TestAttachFlowAgainstFakeUSBIPServer(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	device := Device{Path: "/devices/usb1/1-1", BusID: "1-1", Bus: 1, Number: 1, Speed: SpeedFull, Vendor: 0x1234, Product: 0x5678}
	deviceDescriptor := []byte{18, 1, 0, 2, 0, 0, 0, 8, 0x34, 0x12, 0x78, 0x56, 0, 1, 1, 2, 0, 1}
	config := []byte{9, 2, 25, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 1, 0xff, 0, 0, 0, 7, 5, 0x81, 2, 64, 0, 0}
	var record [312]byte
	copy(record[:], device.Path)
	copy(record[256:288], device.BusID)
	binary.BigEndian.PutUint32(record[288:292], device.Bus)
	binary.BigEndian.PutUint32(record[292:296], device.Number)
	binary.BigEndian.PutUint32(record[296:300], device.Speed)
	binary.BigEndian.PutUint16(record[300:302], device.Vendor)
	binary.BigEndian.PutUint16(record[302:304], device.Product)
	serverDone := make(chan error, 1)
	go func() {
		conn, e := listener.Accept()
		if e != nil {
			serverDone <- e
			return
		}
		defer conn.Close()
		var request [8]byte
		if _, e = io.ReadFull(conn, request[:]); e != nil {
			serverDone <- e
			return
		}
		var reply [8]byte
		binary.BigEndian.PutUint16(reply[0:2], protocolVersion)
		binary.BigEndian.PutUint16(reply[2:4], 5)
		if _, e = conn.Write(reply[:]); e != nil {
			serverDone <- e
			return
		}
		if _, e = conn.Write([]byte{0, 0, 0, 1}); e != nil {
			serverDone <- e
			return
		}
		if _, e = conn.Write(record[:]); e != nil {
			serverDone <- e
			return
		}
		conn.Close()
		conn, e = listener.Accept()
		if e != nil {
			serverDone <- e
			return
		}
		defer conn.Close()
		var importRequest [40]byte
		if _, e = io.ReadFull(conn, importRequest[:]); e != nil {
			serverDone <- e
			return
		}
		if string(importRequest[8:])[:3] != "1-1" {
			serverDone <- io.ErrUnexpectedEOF
			return
		}
		binary.BigEndian.PutUint16(reply[2:4], 3)
		if _, e = conn.Write(reply[:]); e != nil {
			serverDone <- e
			return
		}
		if _, e = conn.Write(record[:]); e != nil {
			serverDone <- e
			return
		}
		for i := 0; i < 8; i++ {
			var packet [48]byte
			if _, e = io.ReadFull(conn, packet[:]); e != nil {
				serverDone <- e
				return
			}
			if binary.BigEndian.Uint32(packet[:4]) != cmdSubmit {
				serverDone <- io.ErrUnexpectedEOF
				return
			}
			setup := packet[40:48]
			var data []byte
			switch setup[1] {
			case 6:
				switch setup[3] {
				case 1:
					data = deviceDescriptor
				case 2:
					data = config
				case 3:
					switch setup[2] {
					case 0:
						data = []byte{4, 3, 0x09, 0x04}
					case 1:
						data = []byte{10, 3, 'T', 0, 'e', 0, 's', 0, 't', 0}
					case 2:
						data = []byte{12, 3, 'M', 0, 'o', 0, 'u', 0, 's', 0, 'e', 0}
					default:
						serverDone <- io.ErrUnexpectedEOF
						return
					}
				default:
					serverDone <- io.ErrUnexpectedEOF
					return
				}
				if n := int(binary.LittleEndian.Uint16(setup[6:8])); n < len(data) {
					data = data[:n]
				}
			case 9: /* remote SET_CONFIGURATION acknowledged */
			default:
				serverDone <- io.ErrUnexpectedEOF
				return
			}
			if e = replyTestPacket(conn, packet, retSubmit, 0, data); e != nil {
				serverDone <- e
				return
			}
		}
		var packet [48]byte
		if _, e = io.ReadFull(conn, packet[:]); e != nil {
			serverDone <- e
			return
		}
		if e = replyTestPacket(conn, packet, retSubmit, 0, []byte{0x5a}); e != nil {
			serverDone <- e
			return
		}
		if _, e = io.ReadFull(conn, packet[:]); e != nil {
			serverDone <- e
			return
		}
		if e = replyTestPacket(conn, packet, retSubmit, -16, nil); e != nil {
			serverDone <- e
			return
		}
		serverDone <- nil
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	address := listener.Addr().String()
	listed, err := List(ctx, address)
	if err != nil || len(listed) != 1 || listed[0].BusID != device.BusID || listed[0].Vendor != device.Vendor {
		t.Fatalf("devlist=%v err=%v", listed, err)
	}
	session, err := Import(ctx, address, listed[0].BusID)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	report, err := session.Inspect(ctx)
	if err != nil {
		t.Fatal(err)
	}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = bridge.ControlDetailed(ctx, [8]byte{0, 9, 1, 0, 0, 0, 0, 0}, nil); err != nil {
		t.Fatal(err)
	}
	completion, err := bridge.TransferDetailed(ctx, 0x81, nil, 1)
	if err != nil || completion.ActualLength != 1 || len(completion.Data) != 1 || completion.Data[0] != 0x5a {
		t.Fatalf("expected one byte from endpoint 0x81, completion=%+v err=%v", completion, err)
	}
	completion, err = bridge.TransferDetailed(ctx, 0x81, nil, 1)
	var transferError *USBTransferError
	if completion.ActualLength != 0 || !errors.As(err, &transferError) || transferError.Status != -16 {
		t.Fatalf("expected simulated EBUSY, completion=%+v err=%v", completion, err)
	}
	select {
	case err := <-serverDone:
		if err != nil {
			t.Fatal(err)
		}
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
}

// TestMassStorageBOTInquiryFlowAgainstFakeUSBIPServer exercises the standard
// Bulk-Only Transport sequence used by Apple's mass-storage driver: CBW OUT,
// data IN, then matching CSW IN. It checks that the bridge preserves endpoint
// direction, payload bytes, and completion lengths over USB/IP.
func TestMassStorageBOTInquiryFlowAgainstFakeUSBIPServer(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	device := Device{Path: "/devices/usb1/1-2", BusID: "1-2", Bus: 1, Number: 2, Speed: SpeedHigh, Vendor: 0x1234, Product: 0x5678}
	session := newSession(client, device)
	defer session.Close()
	configuration := []byte{9, 2, 32, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 2, 8, 6, 0x50, 0, 7, 5, 0x81, 2, 0, 2, 0, 7, 5, 0x01, 2, 0, 2, 0}
	report := DescriptorReport{
		Device:                  device,
		DeviceDescriptor:        "120100020000004034127856000001020301",
		ConfigurationDescriptor: hex.EncodeToString(configuration),
	}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	serverDone := make(chan error, 1)
	go func() {
		configurationRequest, readErr := readTestPacket(peer)
		if readErr == nil && (configurationRequest[41] != 9 || configurationRequest[40] != 0) {
			readErr = errors.New("expected SET_CONFIGURATION before BOT traffic")
		}
		if readErr == nil {
			readErr = replyTestPacket(peer, configurationRequest, retSubmit, 0, nil)
		}
		if readErr != nil {
			serverDone <- readErr
			return
		}

		cbwRequest, readErr := readTestPacket(peer)
		var cbw [31]byte
		if readErr == nil {
			_, readErr = io.ReadFull(peer, cbw[:])
		}
		if readErr == nil && (binary.BigEndian.Uint32(cbwRequest[:4]) != cmdSubmit ||
			binary.BigEndian.Uint32(cbwRequest[16:20]) != 1 || binary.BigEndian.Uint32(cbwRequest[12:16]) != 0 ||
			binary.LittleEndian.Uint32(cbw[0:4]) != 0x43425355 || cbw[15] != 0x12) {
			readErr = errors.New("invalid INQUIRY CBW or USB/IP OUT endpoint")
		}
		if readErr == nil {
			var response [48]byte
			binary.BigEndian.PutUint32(response[:4], retSubmit)
			copy(response[4:8], cbwRequest[4:8])
			binary.BigEndian.PutUint32(response[24:28], 31)
			binary.BigEndian.PutUint32(response[32:36], 0xffffffff)
			_, readErr = peer.Write(response[:])
		}
		if readErr != nil {
			serverDone <- readErr
			return
		}

		dataRequest, readErr := readTestPacket(peer)
		inquiry := []byte("\x00\x00\x05\x02\x1f\x00\x00\x00USBIP   FLASH DISK      1.00")
		if readErr == nil && (binary.BigEndian.Uint32(dataRequest[16:20]) != 1 ||
			binary.BigEndian.Uint32(dataRequest[12:16]) != 1 || binary.BigEndian.Uint32(dataRequest[24:28]) != 36) {
			readErr = errors.New("invalid INQUIRY data-IN request")
		}
		if readErr == nil {
			readErr = replyTestPacket(peer, dataRequest, retSubmit, 0, inquiry)
		}
		if readErr != nil {
			serverDone <- readErr
			return
		}

		cswRequest, readErr := readTestPacket(peer)
		csw := make([]byte, 13)
		binary.LittleEndian.PutUint32(csw[:4], 0x53425355)
		copy(csw[4:8], cbw[4:8])
		if readErr == nil && (binary.BigEndian.Uint32(cswRequest[16:20]) != 1 ||
			binary.BigEndian.Uint32(cswRequest[12:16]) != 1 || binary.BigEndian.Uint32(cswRequest[24:28]) != 13) {
			readErr = errors.New("invalid INQUIRY CSW request")
		}
		if readErr == nil {
			readErr = replyTestPacket(peer, cswRequest, retSubmit, 0, csw)
		}
		serverDone <- readErr
	}()

	if _, err := bridge.ControlDetailed(ctx, [8]byte{0x00, 9, 1, 0, 0, 0, 0, 0}, nil); err != nil {
		t.Fatalf("SET_CONFIGURATION: %v", err)
	}

	cbw := make([]byte, 31)
	binary.LittleEndian.PutUint32(cbw[0:4], 0x43425355)
	binary.LittleEndian.PutUint32(cbw[4:8], 0x10203040)
	binary.LittleEndian.PutUint32(cbw[8:12], 36)
	cbw[12] = 0x80
	cbw[14] = 6
	cbw[15] = 0x12
	if completion, transferErr := bridge.TransferDetailed(ctx, 0x01, cbw, uint32(len(cbw))); transferErr != nil || completion.ActualLength != 31 {
		t.Fatalf("CBW completion=%+v err=%v", completion, transferErr)
	}
	inquiry, err := bridge.TransferDetailed(ctx, 0x81, nil, 36)
	if err != nil || inquiry.ActualLength != 36 || len(inquiry.Data) != 36 || string(inquiry.Data[8:16]) != "USBIP   " {
		t.Fatalf("INQUIRY data completion=%+v err=%v", inquiry, err)
	}
	csw, err := bridge.TransferDetailed(ctx, 0x81, nil, 13)
	if err != nil || csw.ActualLength != 13 || len(csw.Data) != 13 || binary.LittleEndian.Uint32(csw.Data[:4]) != 0x53425355 ||
		binary.LittleEndian.Uint32(csw.Data[4:8]) != 0x10203040 || csw.Data[12] != 0 {
		t.Fatalf("CSW completion=%+v err=%v", csw, err)
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}

func TestMassStorageSingleLUNGetMaxLUNStallIsExpected(t *testing.T) {
	getMaxLUN := [8]byte{0xa1, 0xfe, 0, 0, 0, 0, 1, 0}
	if !isExpectedGetMaxLUNStall(getMaxLUN, &USBTransferError{Status: -32}) {
		t.Fatal("single-LUN GET_MAX_LUN STALL should be identified as expected BOT behavior")
	}
	if isExpectedGetMaxLUNStall(getMaxLUN, &USBTransferError{Status: -71}) {
		t.Fatal("USB protocol error must not be classified as an expected STALL")
	}
	otherControl := [8]byte{0xa1, 0xfd, 0, 0, 0, 0, 1, 0}
	if isExpectedGetMaxLUNStall(otherControl, &USBTransferError{Status: -32}) {
		t.Fatal("unrelated class request STALL must remain distinguishable")
	}
}
