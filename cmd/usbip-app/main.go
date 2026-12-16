//go:build darwin && cgo

package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"strings"
	"sync"
	"time"
	"unsafe"

	"github.com/tarekwasfy01/MacUSBIP/internal/machost"
	"github.com/tarekwasfy01/MacUSBIP/internal/usbipclient"
)

var active struct {
	sync.Mutex
	runtimes       []*machost.Runtime
	server         string
	busIDs         []string
	audioStarting  bool
	audioSession   *usbipclient.Session
	audioConn      *net.UDPConn
	audioInputConn *net.UDPConn
	audioCancel    context.CancelFunc
	audioServer    string
	audioBusID     string
	audioError     string
	audioPackets   uint64
	audioBytes     uint64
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
	if err != nil {
		return reply(map[string]any{"error": err.Error()})
	}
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
				if err == nil {
					results <- serverResult{Address: net.JoinHostPort(address, "3240"), Devices: len(devices)}
				}
			}
		}()
	}
	var queued int
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		values, _ := iface.Addrs()
		for _, value := range values {
			ip, network, err := net.ParseCIDR(value.String())
			if err != nil || ip.To4() == nil {
				continue
			}
			mask, bits := network.Mask.Size()
			if bits != 32 || bits < mask || bits-mask > 8 {
				continue
			}
			base := binary.BigEndian.Uint32(ip.To4().Mask(network.Mask))
			count := 1 << (32 - mask)
			for offset := 1; offset < count-1 && queued < cap(addresses); offset++ {
				var bytes [4]byte
				binary.BigEndian.PutUint32(bytes[:], base+uint32(offset))
				host := net.IPv4(bytes[0], bytes[1], bytes[2], bytes[3])
				if host.Equal(ip) {
					continue
				}
				addresses <- host.String()
				queued++
			}
		}
	}
	close(addresses)
	workers.Wait()
	close(results)
	found := make([]serverResult, 0)
	for server := range results {
		found = append(found, server)
	}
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
	if len(active.runtimes) != 0 || active.audioStarting || active.audioSession != nil {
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
	if active.audioCancel != nil {
		active.audioCancel()
	}
	if active.audioConn != nil {
		_ = active.audioConn.Close()
	}
	if active.audioSession != nil {
		_ = active.audioSession.Close()
	}
	active.audioSession, active.audioConn, active.audioCancel = nil, nil, nil
	active.audioServer, active.audioBusID, active.audioError = "", "", ""
	if len(active.runtimes) != 0 {
		err = active.runtimes[0].Close()
	}
	active.runtimes, active.server, active.busIDs = nil, "", nil
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	return reply(map[string]bool{"ok": true})
}

// USBIPAudioStart captures PCM from the local HAL output bridge and sends it
// to an imported UAC1 USB audio OUT endpoint through normal USB/IP URBs.
//
//export USBIPAudioStart
func USBIPAudioStart(rawServer, rawBusID *C.char) *C.char {
	server := strings.TrimSpace(C.GoString(rawServer))
	busID := strings.TrimSpace(C.GoString(rawBusID))
	active.Lock()
	if active.audioStarting || active.audioSession != nil || len(active.runtimes) != 0 {
		active.Unlock()
		return reply(map[string]string{"error": "Stop existing USB/IP audio or HID attachments before starting USB audio."})
	}
	active.audioStarting = true
	active.audioError = ""
	active.audioPackets, active.audioBytes = 0, 0
	active.Unlock()
	committed := false
	defer func() {
		if !committed {
			active.Lock()
			active.audioStarting = false
			active.Unlock()
		}
	}()

	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	session, err := usbipclient.Import(ctx, server, busID)
	if err != nil {
		return reply(map[string]string{"error": "import audio device: " + err.Error()})
	}
	closeSession := true
	defer func() {
		if closeSession {
			_ = session.Close()
		}
	}()
	report, err := session.Inspect(ctx)
	if err != nil {
		return reply(map[string]string{"error": "inspect audio device: " + err.Error()})
	}
	outputProfile, err := usbipclient.FindAudioProfile(report, usbipclient.AudioOutput)
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	inputProfile, inputProfileErr := usbipclient.FindAudioProfile(report, usbipclient.AudioInput)
	profiles := []usbipclient.AudioProfile{outputProfile}
	if inputProfileErr == nil {
		profiles = append(profiles, inputProfile)
	}
	local, err := net.ResolveUDPAddr("udp4", "127.0.0.1:38761")
	if err != nil {
		return reply(map[string]string{"error": err.Error()})
	}
	conn, err := net.ListenUDP("udp4", local)
	if err != nil {
		return reply(map[string]string{"error": "open HAL PCM input: " + err.Error()})
	}
	closeConn := true
	defer func() {
		if closeConn {
			_ = conn.Close()
		}
	}()
	var inputConn *net.UDPConn
	closeInputConn := false
	if inputProfileErr == nil {
		inputDestination, resolveErr := net.ResolveUDPAddr("udp4", "127.0.0.1:38760")
		if resolveErr != nil {
			return reply(map[string]string{"error": resolveErr.Error()})
		}
		inputConn, err = net.DialUDP("udp4", nil, inputDestination)
		if err != nil {
			return reply(map[string]string{"error": "open HAL microphone bridge: " + err.Error()})
		}
		closeInputConn = true
		defer func() {
			if closeInputConn {
				_ = inputConn.Close()
			}
		}()
	}
	if err = usbipclient.ConfigureAudioStreams(ctx, session, report, profiles...); err != nil {
		return reply(map[string]string{"error": err.Error()})
	}

	streamCtx, streamCancel := context.WithCancel(context.Background())
	active.Lock()
	active.audioStarting = false
	active.audioSession, active.audioConn, active.audioInputConn, active.audioCancel = session, conn, inputConn, streamCancel
	active.audioServer, active.audioBusID, active.audioError = server, busID, ""
	active.Unlock()
	committed, closeSession, closeConn, closeInputConn = true, false, false, false
	streamStarted := time.Now()
	go func() {
		progress := func(packets, bytes uint64) {
			active.Lock()
			if active.audioSession == session {
				active.audioPackets += packets
				active.audioBytes += bytes
			}
			active.Unlock()
		}
		streamErrors := make(chan error, len(profiles))
		go func() {
			streamErrors <- usbipclient.StreamAudioOutputPCMWithProgress(streamCtx, session, outputProfile, usbipclient.NewAudioUDPReader(conn), progress)
		}()
		if inputProfileErr == nil {
			go func() {
				streamErrors <- usbipclient.StreamAudioInputPCM(streamCtx, session, inputProfile, inputConn, progress)
			}()
		}
		streamErr := <-streamErrors
		unexpectedStop := streamCtx.Err() == nil
		streamCancel()
		active.Lock()
		packets, bytes := active.audioPackets, active.audioBytes
		if active.audioSession == session {
			if unexpectedStop && streamErr != nil {
				active.audioError = streamErr.Error()
			} else if unexpectedStop {
				active.audioError = "USB audio PCM stream ended unexpectedly"
			}
			active.audioSession, active.audioConn, active.audioInputConn, active.audioCancel = nil, nil, nil, nil
			active.audioStarting = false
		}
		active.Unlock()
		fmt.Fprintf(os.Stderr, "USBIP_AUDIO_STREAM_END busID=%s packets=%d bytes=%d elapsed=%s error=%v\n",
			busID, packets, bytes, time.Since(streamStarted).Round(time.Millisecond), streamErr)
		_ = conn.Close()
		if inputConn != nil {
			_ = inputConn.Close()
		}
		_ = session.Close()
	}()
	details := map[string]any{"ok": true, "device": report.Device, "product": report.ProductName,
		"direction": "HAL output to USB audio OUT", "outputEndpoint": outputProfile.Endpoint,
		"uacVersion": outputProfile.UACVersion, "sampleRate": 48000,
		"outputChannels": outputProfile.Channels, "halOutputPort": 38761}
	if inputProfileErr == nil {
		details["direction"] = "full duplex: HAL output to USB OUT and USB IN to HAL microphone"
		details["inputEndpoint"], details["inputChannels"], details["halInputPort"] = inputProfile.Endpoint, inputProfile.Channels, 38760
	} else {
		details["inputUnavailable"] = inputProfileErr.Error()
	}
	return reply(details)
}

//export USBIPAudioStop
func USBIPAudioStop() *C.char {
	active.Lock()
	session, conn, inputConn, cancel := active.audioSession, active.audioConn, active.audioInputConn, active.audioCancel
	active.audioSession, active.audioConn, active.audioInputConn, active.audioCancel = nil, nil, nil, nil
	active.audioServer, active.audioBusID, active.audioError = "", "", ""
	active.Unlock()
	if cancel != nil {
		cancel()
	}
	if conn != nil {
		_ = conn.Close()
	}
	if inputConn != nil {
		_ = inputConn.Close()
	}
	if session != nil {
		_ = session.Close()
	}
	return reply(map[string]bool{"ok": true})
}

//export USBIPAudioStatus
func USBIPAudioStatus() *C.char {
	active.Lock()
	defer active.Unlock()
	return reply(map[string]any{"running": active.audioSession != nil, "starting": active.audioStarting,
		"server": active.audioServer, "busID": active.audioBusID, "packets": active.audioPackets,
		"bytes": active.audioBytes, "error": active.audioError})
}

//export USBIPFree
func USBIPFree(value *C.char) { C.free(unsafe.Pointer(value)) }

func main() {}
