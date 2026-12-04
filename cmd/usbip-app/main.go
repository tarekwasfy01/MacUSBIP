//go:build darwin && cgo

package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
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
