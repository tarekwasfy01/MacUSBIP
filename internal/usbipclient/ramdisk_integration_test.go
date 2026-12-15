package usbipclient

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"os/exec"
	"regexp"
	"testing"
	"time"
)

// This test starts its own loopback-only RAM target. It never opens a physical disk.
func TestRAMDiskWireRoundTrip(t *testing.T) {
	if os.Getenv("MACUSBIP_SIMULATOR_TEST") != "1" {
		t.Skip("set MACUSBIP_SIMULATOR_TEST=1 to run the Python RAM target")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "python3", "-u", "../../tools/usbip-scsi-ramdisk.py", "--port", "0")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait() }()
	reader := bufio.NewReader(stdout)
	line, err := reader.ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	match := regexp.MustCompile(`127\.0\.0\.1:[0-9]+`).FindString(line)
	if match == "" {
		t.Fatalf("invalid simulator address: %q", line)
	}
	go func() { _, _ = io.Copy(io.Discard, reader) }()

	session, err := Import(ctx, match, "sim-1")
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	if session.Device.Vendor != 0xcafe || session.Device.Product != 0x4001 {
		t.Fatal("unexpected simulator identity")
	}
	report, err := session.Inspect(ctx)
	if err != nil {
		t.Fatal(err)
	}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := bridge.ControlDetailed(ctx, [8]byte{0, 9, 1, 0, 0, 0, 0, 0}, nil); err != nil {
		t.Fatal(err)
	}

	makeCBW := func(tag uint32, op byte, lba uint32, blocks uint16, in bool) []byte {
		cbw := make([]byte, 31)
		binary.LittleEndian.PutUint32(cbw[:4], 0x43425355)
		binary.LittleEndian.PutUint32(cbw[4:8], tag)
		binary.LittleEndian.PutUint32(cbw[8:12], uint32(blocks)*512)
		if in {
			cbw[12] = 0x80
		}
		cbw[14], cbw[15] = 10, op
		binary.BigEndian.PutUint32(cbw[17:21], lba)
		binary.BigEndian.PutUint16(cbw[22:24], blocks)
		return cbw
	}
	send := func(endpoint byte, data []byte, length uint32) TransferCompletion {
		t.Helper()
		result, err := bridge.TransferDetailed(ctx, endpoint, data, length)
		if err != nil {
			t.Fatalf("endpoint %02x: %v", endpoint, err)
		}
		if result.ActualLength != length {
			t.Fatalf("endpoint %02x: got %d of %d", endpoint, result.ActualLength, length)
		}
		return result
	}
	status := func(tag uint32) {
		t.Helper()
		csw := send(0x81, nil, 13).Data
		if len(csw) != 13 || binary.LittleEndian.Uint32(csw[:4]) != 0x53425355 ||
			binary.LittleEndian.Uint32(csw[4:8]) != tag || binary.LittleEndian.Uint32(csw[8:12]) != 0 || csw[12] != 0 {
			t.Fatalf("bad CSW %x", csw)
		}
	}
	// The large read exercises the BOT translation against a separate process.
	// Use a disposable area of this RAM image only.
	payload := bytes.Repeat([]byte{0x5a, 0xc3, 0x17, 0x81}, 128)
	send(0x01, makeCBW(1, 0x2a, 3000, 1, false), 31)
	send(0x01, payload, 512)
	status(1)
	send(0x01, makeCBW(2, 0x28, 2998, 12, true), 31)
	data := send(0x81, nil, 12*512).Data
	status(2)
	if len(data) != 12*512 || !bytes.Equal(data[2*512:3*512], payload) {
		t.Fatal(fmt.Sprintf("RAM readback mismatch: %d bytes", len(data)))
	}
}
