//go:build darwin && cgo

package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"net"
	"encoding/binary"
	"os"
	"strings"
	"sync"
	"time"
	"unsafe"

	"usbip-mac/internal/machost"
	"usbip-mac/internal/usbipclient"
)

var active struct {
	sync.Mutex
	runtimes []*machost.Runtime
	server   string
	busIDs   []string
}

func setUSBIPTracing(enabled bool) {
	if enabled {
		_ = os.Setenv("VCOM_USBIP_TRACE_CI", "1")
		return
	}
	_ = os.Unsetenv("VCOM_USBIP_TRACE_CI")
}

//export USBIPSetDebugLogging
func USBIPSetDebugLogging(enabled C.int) {
	setUSBIPTracing(enabled != 0)
}

type serverResult struct {
	Address string `json:"address"`
	Devices int    `json:"devices"`
}

//export USBIPDiscover
func USBIPDiscover() *C.char {
	interfaces, err := net.Interfaces()
	if err != nil { return reply(map[string]any{"error": err.Error()}) }
	addresses := make(chan string, 512)
	results := make(chan serverResult, 512)
	var workers sync.WaitGroup
	for i := 0; i < 48; i++ {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for address := range addresses {
				ctx, cancel := context.WithTimeout(context.Background(), 800*time.Millisecond)
				devices, err := usbipclient.List(ctx, net.JoinHostPort(address, "3240"))
				cancel()
				if err == nil { results <- serverResult{Address: net.JoinHostPort(address, "3240"), Devices: len(devices)} }
			}
		}()
	}
	var queued int
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 { continue }
		values, _ := iface.Addrs()
		for _, value := range values {
			ip, network, err := net.ParseCIDR(value.String())
			if err != nil || ip.To4() == nil { continue }
			mask, bits := network.Mask.Size()
			if bits != 32 || bits < mask || bits-mask > 8 { continue }
			base := binary.BigEndian.Uint32(ip.To4().Mask(network.Mask))
			count := 1 << (32-mask)
			for offset := 1; offset < count-1 && queued < cap(addresses); offset++ {
				var bytes [4]byte
				binary.BigEndian.PutUint32(bytes[:], base+uint32(offset))
				host := net.IPv4(bytes[0], bytes[1], bytes[2], bytes[3])
				if host.Equal(ip) { continue }
				addresses <- host.String()
				queued++
			}
		}
	}
	close(addresses)
	workers.Wait()
	close(results)
	found := make([]serverResult, 0)
	for server := range results { found = append(found, server) }
	return reply(map[string]any{"servers": found, "scanned": queued, "port": 3240})
}

func reply(value any) *C.char {
	data, _ := json.Marshal(value)
	return C.CString(string(data))
}

//export USBIPList
func USBIPList(raw *C.char) *C.char {
	server := strings.TrimSpace(C.GoString(raw))
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	devices, err := usbipclient.List(ctx, server)
	if err != nil {
		return reply(map[string]any{"error": err.Error()})
	}
	return reply(map[string]any{"devices": devices})
}

//export USBIPInspect
func USBIPInspect(rawServer, rawBusID *C.char) *C.char {
	server := strings.TrimSpace(C.GoString(rawServer))
	busID := strings.TrimSpace(C.GoString(rawBusID))
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	session, err := usbipclient.Import(ctx, server, busID)
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	defer session.Close()
	report, err := session.Inspect(ctx)
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	plan, err := report.Plan()
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	return reply(map[string]any{"device": report.Device, "descriptors": report, "plan": plan})
}

//export USBIPAttach
func USBIPAttach(rawServer, rawIDs *C.char) *C.char {
	server := strings.TrimSpace(C.GoString(rawServer))
	var ids []string
	for _, value := range strings.Split(C.GoString(rawIDs), ",") {
		id := strings.TrimSpace(value)
		if id != "" && !contains(ids, id) {
			ids = append(ids, id)
		}
	}
	active.Lock()
	defer active.Unlock()
	if len(active.runtimes) != 0 {
		return reply(map[string]string{"error": "Detach the current devices before connecting to another server."})
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	runtimes, reports, err := machost.StartImportedDevices(ctx, server, ids)
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	active.runtimes, active.server, active.busIDs = runtimes, server, ids
	devices := make([]usbipclient.Device, len(reports))
	for i, report := range reports {
		devices[i] = report.Device
	}
	return reply(map[string]any{"devices": devices})
}

func contains(values []string, value string) bool {
	for _, item := range values {
		if item == value {
			return true
		}
	}
	return false
}

//export USBIPDetach
func USBIPDetach() *C.char {
	active.Lock()
	defer active.Unlock()
	var err error
	if len(active.runtimes) != 0 {
		err = active.runtimes[0].Close()
	}
	active.runtimes, active.server, active.busIDs = nil, "", nil
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	return reply(map[string]bool{"ok": true})
}

//export USBIPFree
func USBIPFree(value *C.char) { C.free(unsafe.Pointer(value)) }

func main() {}
