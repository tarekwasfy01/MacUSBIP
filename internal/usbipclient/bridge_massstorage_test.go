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

func TestDeviceBridgeForwardsNoDataBOTCommandsAndRealStatus(t *testing.T) {
	for _, opcode := range []byte{0x00, 0x1e} {
		t.Run(scsiCommandName(opcode), func(t *testing.T) {
			client, peer := net.Pipe()
			defer peer.Close()
			device := Device{Path: "/devices/usb1/1-2", BusID: "1-2", Bus: 1, Number: 2, Speed: SpeedHigh, Vendor: 0x1234, Product: 0x5678}
			session := newSession(client, device)
			defer session.Close()
			configuration := []byte{9, 2, 32, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 2, 8, 6, 0x50, 0, 7, 5, 0x81, 2, 0, 2, 0, 7, 5, 0x01, 2, 0, 2, 0}
			report := DescriptorReport{Device: device, DeviceDescriptor: "120100020000004034127856000001020301", ConfigurationDescriptor: hex.EncodeToString(configuration)}
			bridge, err := NewDeviceBridge(session, report)
			if err != nil {
				t.Fatal(err)
			}
			bridge.configured = true
			cbw := make([]byte, 31)
			binary.LittleEndian.PutUint32(cbw[:4], 0x43425355)
			binary.LittleEndian.PutUint32(cbw[4:8], 0x12345678)
			cbw[14], cbw[15], cbw[19] = 6, opcode, 1
			csw := make([]byte, 13)
			binary.LittleEndian.PutUint32(csw[:4], 0x53425355)
			binary.LittleEndian.PutUint32(csw[4:8], 0x12345678)
			csw[12] = 1 // The physical device reported command failure.
			done := make(chan error, 1)
			go func() {
				request, err := readTestPacket(peer)
				var actual [31]byte
				if err == nil {
					_, err = io.ReadFull(peer, actual[:])
				}
				if err == nil && (binary.BigEndian.Uint32(request[12:16]) != 0 || string(actual[:]) != string(cbw)) {
					err = errors.New("CBW was not forwarded intact")
				}
				if err == nil {
					// OUT completions carry the byte count but no payload.
					var response [48]byte
					binary.BigEndian.PutUint32(response[:4], retSubmit)
					copy(response[4:8], request[4:8])
					binary.BigEndian.PutUint32(response[24:28], 31)
					_, err = peer.Write(response[:])
				}
				if err != nil {
					done <- err
					return
				}
				request, err = readTestPacket(peer)
				if err == nil && (binary.BigEndian.Uint32(request[12:16]) != 1 || binary.BigEndian.Uint32(request[24:28]) != 13) {
					err = errors.New("invalid CSW request")
				}
				if err == nil {
					err = replyTestPacket(peer, request, retSubmit, 0, csw)
				}
				done <- err
			}()
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			out, err := bridge.TransferDetailed(ctx, 0x01, cbw, 31)
			if err != nil || out.ActualLength != 31 {
				t.Fatalf("CBW: %+v %v", out, err)
			}
			in, err := bridge.TransferDetailed(ctx, 0x81, nil, 13)
			if err != nil || string(in.Data) != string(csw) {
				t.Fatalf("physical CSW: %+v %v", in, err)
			}
			if err := <-done; err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestDeviceBridgeSplitsLargeBOTReadIntoSmallSCSICommands(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	device := Device{Path: "/devices/usb1/1-2", BusID: "1-2", Bus: 1, Number: 2, Speed: SpeedHigh, Vendor: 0x1234, Product: 0x5678}
	session := newSession(client, device)
	defer session.Close()
	configuration := []byte{9, 2, 32, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 2, 8, 6, 0x50, 0, 7, 5, 0x81, 2, 0, 2, 0, 7, 5, 0x01, 2, 0, 2, 0}
	report := DescriptorReport{Device: device, DeviceDescriptor: "120100020000004034127856000001020301", ConfigurationDescriptor: hex.EncodeToString(configuration)}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	bridge.configured = true
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	serverDone := make(chan error, 1)
	go func() {
		for i, chunk := range []struct{ lba, blocks uint32 }{{2048, 4}, {2052, 4}, {2056, 4}} {
			cbwRequest, readErr := readTestPacket(peer)
			var cbw [31]byte
			if readErr == nil {
				_, readErr = io.ReadFull(peer, cbw[:])
			}
			tag := uint32(0x10203041 + i)
			if readErr == nil && (binary.BigEndian.Uint32(cbwRequest[12:16]) != 0 || binary.BigEndian.Uint32(cbwRequest[16:20]) != 1 ||
				binary.BigEndian.Uint32(cbwRequest[24:28]) != 31 || binary.LittleEndian.Uint32(cbw[:4]) != 0x43425355 ||
				binary.LittleEndian.Uint32(cbw[4:8]) != tag || binary.LittleEndian.Uint32(cbw[8:12]) != chunk.blocks*512 ||
				cbw[15] != 0x28 || binary.BigEndian.Uint32(cbw[17:21]) != chunk.lba || binary.BigEndian.Uint16(cbw[22:24]) != uint16(chunk.blocks)) {
				readErr = errors.New("invalid split READ_10 command")
			}
			if readErr == nil {
				var response [48]byte
				binary.BigEndian.PutUint32(response[:4], retSubmit)
				copy(response[4:8], cbwRequest[4:8])
				binary.BigEndian.PutUint32(response[24:28], 31)
				_, readErr = peer.Write(response[:])
			}
			if readErr != nil {
				serverDone <- readErr
				return
			}

			dataRequest, readErr := readTestPacket(peer)
			chunkData := make([]byte, chunk.blocks*512)
			for j := range chunkData {
				chunkData[j] = byte(i + 1)
			}
			if readErr == nil && (binary.BigEndian.Uint32(dataRequest[12:16]) != 1 || binary.BigEndian.Uint32(dataRequest[16:20]) != 1 || binary.BigEndian.Uint32(dataRequest[24:28]) != uint32(len(chunkData))) {
				readErr = errors.New("invalid split READ_10 data phase")
			}
			if readErr == nil {
				readErr = replyTestPacket(peer, dataRequest, retSubmit, 0, chunkData)
			}
			if readErr != nil {
				serverDone <- readErr
				return
			}

			cswRequest, readErr := readTestPacket(peer)
			if readErr == nil && (binary.BigEndian.Uint32(cswRequest[12:16]) != 1 || binary.BigEndian.Uint32(cswRequest[16:20]) != 1 || binary.BigEndian.Uint32(cswRequest[24:28]) != 13) {
				readErr = errors.New("invalid split READ_10 CSW request")
			}
			csw := make([]byte, 13)
			binary.LittleEndian.PutUint32(csw[:4], 0x53425355)
			binary.LittleEndian.PutUint32(csw[4:8], tag)
			if readErr == nil {
				readErr = replyTestPacket(peer, cswRequest, retSubmit, 0, csw)
			}
			if readErr != nil {
				serverDone <- readErr
				return
			}
		}
		serverDone <- nil
	}()

	cbw := make([]byte, 31)
	binary.LittleEndian.PutUint32(cbw[:4], 0x43425355)
	binary.LittleEndian.PutUint32(cbw[4:8], 0x10203040)
	binary.LittleEndian.PutUint32(cbw[8:12], 12*512)
	cbw[12], cbw[14], cbw[15] = 0x80, 10, 0x28
	binary.BigEndian.PutUint32(cbw[17:21], 2048)
	binary.BigEndian.PutUint16(cbw[22:24], 12)
	if completion, transferErr := bridge.TransferDetailed(ctx, 0x01, cbw, uint32(len(cbw))); transferErr != nil || completion.ActualLength != 31 {
		t.Fatalf("original CBW completion=%+v err=%v", completion, transferErr)
	}
	data, err := bridge.TransferDetailed(ctx, 0x81, nil, 12*512)
	if err != nil || data.ActualLength != 12*512 || len(data.Data) != 12*512 {
		t.Fatalf("original data phase completion=%+v err=%v", data, err)
	}
	if data.Data[0] != 1 || data.Data[4*512] != 2 || data.Data[8*512] != 3 {
		t.Fatalf("split data chunks are out of order: first=%d second=%d third=%d", data.Data[0], data.Data[4*512], data.Data[8*512])
	}
	csw, err := bridge.TransferDetailed(ctx, 0x81, nil, 13)
	if err != nil || len(csw.Data) != 13 || binary.LittleEndian.Uint32(csw.Data[:4]) != 0x53425355 || binary.LittleEndian.Uint32(csw.Data[4:8]) != 0x10203040 || csw.Data[12] != 0 {
		t.Fatalf("original CSW completion=%+v err=%v", csw, err)
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
}

func TestDeviceBridgeCachesSuccessfulMassStorageGetMaxLUN(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	device := Device{Path: "/devices/usb1/1-2", BusID: "1-2", Bus: 1, Number: 2, Speed: SpeedHigh, Vendor: 0x1234, Product: 0x5678}
	session := newSession(client, device)
	defer session.Close()
	configuration := []byte{9, 2, 32, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 2, 8, 6, 0x50, 0, 7, 5, 0x81, 2, 0, 2, 0, 7, 5, 0x01, 2, 0, 2, 0}
	report := DescriptorReport{Device: device, DeviceDescriptor: "120100020000004034127856000001020301", ConfigurationDescriptor: hex.EncodeToString(configuration)}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	serverDone := make(chan error, 1)
	go func() {
		request, readErr := readTestPacket(peer)
		if readErr == nil {
			readErr = replyTestPacket(peer, request, retSubmit, 0, []byte{0})
		}
		serverDone <- readErr
	}()
	setup := [8]byte{0xa1, 0xfe, 0, 0, 0, 0, 1, 0}
	first, err := bridge.ControlDetailed(context.Background(), setup, nil)
	if err != nil || first.ActualLength != 1 || len(first.Data) != 1 || first.Data[0] != 0 {
		t.Fatalf("first GET_MAX_LUN completion=%+v err=%v", first, err)
	}
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
	second, err := bridge.ControlDetailed(context.Background(), setup, nil)
	if err != nil || second.ActualLength != 1 || len(second.Data) != 1 || second.Data[0] != 0 {
		t.Fatalf("cached GET_MAX_LUN completion=%+v err=%v", second, err)
	}
}
