package usbipclient

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"os"
	"strings"
	"testing"
	"time"
)

func uac1TestReport(speed uint32, endpoint byte, rate uint32, frequencyControl bool) DescriptorReport {
	config := []byte{
		9, 2, 0, 0, 1, 1, 0, 0x80, 50, // configuration
		9, 4, 1, 0, 0, 1, 2, 0, 0, // AudioStreaming alt 0
		9, 4, 1, 1, 1, 1, 2, 0, 0, // AudioStreaming alt 1
		7, 0x24, 1, 1, 1, 1, 0, // AS_GENERAL, PCM
		11, 0x24, 2, 1, 2, 2, 16, 1, // FORMAT_TYPE_I: stereo, 16-bit, one rate
		byte(rate), byte(rate >> 8), byte(rate >> 16),
		9, 5, endpoint, 5, 192, 0, 1, 0, 0, // isochronous data endpoint, 1 ms, 192 B
	}
	if frequencyControl {
		config = append(config, 7, 0x25, 1, 1, 0, 0, 0) // sampling-frequency control
	}
	config[2], config[3] = byte(len(config)), byte(len(config)>>8)
	return DescriptorReport{Device: Device{Speed: speed}, ConfigurationDescriptor: hex.EncodeToString(config)}
}

func motuM4TestReport(t *testing.T) DescriptorReport {
	t.Helper()
	data, err := os.ReadFile("testdata/motu-m4-config.hex")
	if err != nil {
		t.Fatal(err)
	}
	return DescriptorReport{Device: Device{Speed: SpeedHigh}, ConfigurationDescriptor: strings.TrimSpace(string(data))}
}

func TestFindAudioProfileMOTUM4UAC2(t *testing.T) {
	report := motuM4TestReport(t)
	for _, test := range []struct {
		name            string
		direction       AudioDirection
		endpoint        uint8
		interfaceNumber uint8
	}{
		{name: "speaker OUT", direction: AudioOutput, endpoint: 0x01, interfaceNumber: 1},
		{name: "microphone IN", direction: AudioInput, endpoint: 0x81, interfaceNumber: 2},
	} {
		t.Run(test.name, func(t *testing.T) {
			profile, err := FindAudioProfile(report, test.direction)
			if err != nil {
				t.Fatal(err)
			}
			if profile.UACVersion != 2 || profile.InterfaceNumber != test.interfaceNumber || profile.Alternate != 1 ||
				profile.Endpoint != test.endpoint || profile.AudioControlInterface != 0 || profile.ClockSourceID != 1 ||
				!profile.ClockFrequencyControl || profile.Channels != 4 || profile.SubslotBytes != 4 ||
				profile.BitResolution != 24 || profile.MaxPacket != 400 || profile.ServiceMicros != 125 || profile.USBIPInterval != 1 {
				t.Fatalf("unexpected MOTU M4 profile: %+v", profile)
			}
		})
	}
}

func TestFindAudioProfileUAC1IsochronousDirections(t *testing.T) {
	for _, test := range []struct {
		name      string
		direction AudioDirection
		endpoint  byte
		freqCtl   bool
	}{
		{name: "microphone IN", direction: AudioInput, endpoint: 0x81, freqCtl: true},
		{name: "speaker OUT", direction: AudioOutput, endpoint: 0x01},
	} {
		t.Run(test.name, func(t *testing.T) {
			profile, err := FindAudioProfile(uac1TestReport(SpeedFull, test.endpoint, 48000, test.freqCtl), test.direction)
			if err != nil {
				t.Fatal(err)
			}
			if profile.InterfaceNumber != 1 || profile.Alternate != 1 || profile.Endpoint != test.endpoint ||
				profile.Channels != 2 || profile.SubslotBytes != 2 || profile.BitResolution != 16 ||
				profile.ServiceMicros != 1000 || profile.MaxPacket != 192 || profile.FrequencyControl != test.freqCtl {
				t.Fatalf("unexpected audio profile: %+v", profile)
			}
		})
	}
}

func TestFindAudioProfileRejectsUnsupportedAudio(t *testing.T) {
	for _, test := range []struct {
		name, report string
		direction    AudioDirection
		speed        uint32
	}{
		{name: "wrong direction", report: uac1TestReport(SpeedFull, 0x81, 48000, false).ConfigurationDescriptor, direction: AudioOutput, speed: SpeedFull},
		{name: "unsupported sample rate", report: uac1TestReport(SpeedFull, 0x81, 44100, false).ConfigurationDescriptor, direction: AudioInput, speed: SpeedFull},
		{name: "low speed", report: uac1TestReport(SpeedLow, 0x81, 48000, false).ConfigurationDescriptor, direction: AudioInput, speed: SpeedLow},
		{name: "unknown direction", report: uac1TestReport(SpeedFull, 0x81, 48000, false).ConfigurationDescriptor, direction: "duplex", speed: SpeedFull},
	} {
		t.Run(test.name, func(t *testing.T) {
			if _, err := FindAudioProfile(DescriptorReport{Device: Device{Speed: test.speed}, ConfigurationDescriptor: test.report}, test.direction); err == nil {
				t.Fatal("expected profile selection to fail")
			}
		})
	}
}

func TestFindAudioProfileRejectsMalformedDescriptors(t *testing.T) {
	if _, err := FindAudioProfile(DescriptorReport{Device: Device{Speed: SpeedFull}, ConfigurationDescriptor: "0902ff"}, AudioInput); err == nil {
		t.Fatal("expected malformed descriptor to fail")
	}
}

func TestAudioPacketizerDistributesHighSpeedFrames(t *testing.T) {
	packetizer, err := NewAudioPacketizer(AudioProfile{
		MaxPacket: 192, Transactions: 1, ServiceMicros: 125,
		Channels: 2, SubslotBytes: 2, SampleRates: []uint32{48000},
	})
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 8; i++ {
		got, err := packetizer.NextPacketBytes()
		if err != nil {
			t.Fatal(err)
		}
		if got != 24 {
			t.Fatalf("packet %d = %d bytes, want 24", i, got)
		}
	}
}

func TestReadHALPCMFrameDownmixesStereoToMono(t *testing.T) {
	stereo := make([]byte, 8)
	binary.LittleEndian.PutUint16(stereo[0:2], uint16(int16(1000)))
	binary.LittleEndian.PutUint16(stereo[2:4], uint16(int16(3000)))
	negative := int16(-1000)
	binary.LittleEndian.PutUint16(stereo[4:6], uint16(negative))
	binary.LittleEndian.PutUint16(stereo[6:8], uint16(int16(1000)))
	mono := make([]byte, 4)
	if err := readHALPCMFrame(bytes.NewReader(stereo), mono, 1); err != nil {
		t.Fatal(err)
	}
	if first, second := int16(binary.LittleEndian.Uint16(mono[:2])), int16(binary.LittleEndian.Uint16(mono[2:])); first != 2000 || second != 0 {
		t.Fatalf("downmix samples = %d, %d; want 2000, 0", first, second)
	}
}

func TestReadHALPCMFrameExpandsStereoS16ToMOTUFourChannelS24(t *testing.T) {
	stereo := make([]byte, 8)
	binary.LittleEndian.PutUint16(stereo[0:2], uint16(int16(1000)))
	negativeTwoThousand, minSample, maxSample := int16(-2000), int16(-32768), int16(32767)
	binary.LittleEndian.PutUint16(stereo[2:4], uint16(negativeTwoThousand))
	binary.LittleEndian.PutUint16(stereo[4:6], uint16(minSample))
	binary.LittleEndian.PutUint16(stereo[6:8], uint16(maxSample))
	usb := make([]byte, 32)
	if err := readHALPCMFrameFormat(bytes.NewReader(stereo), usb, 4, 4, 24); err != nil {
		t.Fatal(err)
	}
	want := []byte{
		0x00, 0xe8, 0x03, 0x00, 0x00, 0x30, 0xf8, 0xff,
		0x00, 0xe8, 0x03, 0x00, 0x00, 0x30, 0xf8, 0xff,
		0x00, 0x00, 0x80, 0xff, 0x00, 0xff, 0x7f, 0x00,
		0x00, 0x00, 0x80, 0xff, 0x00, 0xff, 0x7f, 0x00,
	}
	if !bytes.Equal(usb, want) {
		t.Fatalf("USB PCM = % x, want % x", usb, want)
	}
}

func TestReadHALFourChannelPCMMapsEachMOTUOutputIndependently(t *testing.T) {
	values := []int16{1000, -2000, 3000, -4000}
	source := make([]byte, len(values)*2)
	for i, value := range values {
		binary.LittleEndian.PutUint16(source[i*2:], uint16(value))
	}
	target := make([]byte, 16)
	if err := readHALPCMChannels(bytes.NewReader(source), target, 4, 4, 4, 24); err != nil {
		t.Fatal(err)
	}
	for i, value := range values {
		want := int32(value) << 8
		got := int32(binary.LittleEndian.Uint32(target[i*4:]))
		if got != want {
			t.Fatalf("channel %d got %#x, want %#x", i+1, got, want)
		}
	}
}

func TestDecodeUSBFourChannelS24InputToHALPCM(t *testing.T) {
	profile := AudioProfile{Channels: 4, SubslotBytes: 4, BitResolution: 24}
	values := []int16{1000, -2000, 3000, -4000}
	usb := make([]byte, 16)
	for i, value := range values {
		binary.LittleEndian.PutUint32(usb[i*4:], uint32(int32(value)<<16))
	}
	hal, err := decodeUSBPCMToS16(usb, profile)
	if err != nil {
		t.Fatal(err)
	}
	for i, value := range values {
		if got := int16(binary.LittleEndian.Uint16(hal[i*2:])); got != value {
			t.Fatalf("channel %d got %d, want %d", i+1, got, value)
		}
	}
}

func TestStreamAudioInputPCMForwardsFourChannelIsochronousINToHAL(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	session := newSession(client, Device{Bus: 20, Number: 10, Speed: SpeedHigh})
	profile := AudioProfile{Endpoint: 0x81, Channels: 4, SubslotBytes: 4, BitResolution: 24,
		ServiceMicros: 10_000, USBIPInterval: 1, MaxPacket: 8192, Transactions: 1, SampleRates: []uint32{48000}}
	receiver, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer receiver.Close()
	destination, err := net.DialUDP("udp4", nil, receiver.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	defer destination.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	streamDone := make(chan error, 1)
	go func() { streamDone <- StreamAudioInputPCM(ctx, session, profile, destination, nil) }()

	request, err := readTestPacket(peer)
	if err != nil {
		t.Fatal(err)
	}
	if binary.BigEndian.Uint32(request[12:16]) != 1 || binary.BigEndian.Uint32(request[16:20]) != 1 ||
		binary.BigEndian.Uint32(request[24:28]) != 480*4*4 || binary.BigEndian.Uint32(request[32:36]) != 1 {
		t.Fatalf("unexpected USB audio IN request header: direction=%d endpoint=%d length=%d packets=%d",
			binary.BigEndian.Uint32(request[12:16]), binary.BigEndian.Uint32(request[16:20]),
			binary.BigEndian.Uint32(request[24:28]), binary.BigEndian.Uint32(request[32:36]))
	}
	var requestedPacket [16]byte
	if _, err := io.ReadFull(peer, requestedPacket[:]); err != nil {
		t.Fatal(err)
	}
	if binary.BigEndian.Uint32(requestedPacket[4:8]) != 480*4*4 {
		t.Fatalf("requested iso packet bytes=%d", binary.BigEndian.Uint32(requestedPacket[4:8]))
	}
	values := []int16{1000, -2000, 3000, -4000}
	usb := make([]byte, 480*4*4)
	for frame := 0; frame < 480; frame++ {
		for channel, value := range values {
			binary.LittleEndian.PutUint32(usb[(frame*4+channel)*4:], uint32(int32(value)<<16))
		}
	}
	var response [48]byte
	binary.BigEndian.PutUint32(response[:4], retSubmit)
	copy(response[4:8], request[4:8])
	copy(response[8:20], request[8:20])
	binary.BigEndian.PutUint32(response[24:28], uint32(len(usb)))
	binary.BigEndian.PutUint32(response[32:36], 1)
	if _, err := peer.Write(response[:]); err != nil {
		t.Fatal(err)
	}
	if _, err := peer.Write(usb); err != nil {
		t.Fatal(err)
	}
	var completedPacket [16]byte
	binary.BigEndian.PutUint32(completedPacket[4:8], uint32(len(usb)))
	binary.BigEndian.PutUint32(completedPacket[8:12], uint32(len(usb)))
	if _, err := peer.Write(completedPacket[:]); err != nil {
		t.Fatal(err)
	}
	if err := receiver.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 480*4*2)
	n, _, err := receiver.ReadFromUDP(got)
	if err != nil {
		t.Fatal(err)
	}
	if n != len(got) {
		t.Fatalf("HAL PCM bytes=%d, want %d", n, len(got))
	}
	for frame := 0; frame < 480; frame++ {
		for channel, want := range values {
			gotSample := int16(binary.LittleEndian.Uint16(got[(frame*4+channel)*2:]))
			if gotSample != want {
				t.Fatalf("frame %d channel %d sample=%d, want %d", frame, channel+1, gotSample, want)
			}
		}
	}
	// Consume a possible next batch. Whether the reader observes cancellation
	// before or after queueing it, do not let net.Pipe's unbuffered write stall.
	go func() {
		if next, readErr := readTestPacket(peer); readErr == nil {
			packetCount := binary.BigEndian.Uint32(next[32:36])
			_, _ = io.CopyN(io.Discard, peer, int64(packetCount)*16)
		}
	}()
	cancel()
	streamErr := <-streamDone
	_ = session.Close()
	if !errors.Is(streamErr, context.Canceled) && !errors.Is(streamErr, ErrSessionClosed) {
		t.Fatalf("input stream stop error=%v", streamErr)
	}
}

func TestSendAudioOutputPCMReachesUSBIPIsochronousOUT(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	session := newSession(client, Device{Bus: 1, Number: 2, Speed: SpeedFull})
	defer session.Close()
	report := uac1TestReport(SpeedFull, 0x01, 48000, false)
	configuration, _ := hex.DecodeString(report.ConfigurationDescriptor)
	configuration[5] = 3
	report.ConfigurationDescriptor = hex.EncodeToString(configuration)
	profile, err := FindAudioProfile(report, AudioOutput)
	if err != nil {
		t.Fatal(err)
	}
	pcm := make([]byte, 480*8)      // Four-channel HAL source, 10 ms at 48 kHz.
	wantPCM := make([]byte, 192*10) // Two-channel USB speaker output.
	for frame := 0; frame < 48*10; frame++ {
		sample := int16(math.Sin(2*math.Pi*440*float64(frame)/48000) * 8192)
		for channel := 0; channel < 2; channel++ {
			binary.LittleEndian.PutUint16(pcm[frame*8+channel*2:], uint16(sample))
		}
		binary.LittleEndian.PutUint16(wantPCM[frame*4:], uint16(sample))
		binary.LittleEndian.PutUint16(wantPCM[frame*4+2:], uint16(sample))
	}
	pcmReceiver, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer pcmReceiver.Close()
	pcmSender, err := net.DialUDP("udp4", nil, pcmReceiver.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	defer pcmSender.Close()
	if _, err := pcmSender.Write(pcm); err != nil {
		t.Fatal(err)
	}
	serverDone := make(chan error, 1)
	go func() {
		for _, wantRequest := range []byte{9, 11} {
			packet, readErr := readTestPacket(peer)
			if readErr == nil && packet[41] != wantRequest {
				readErr = io.ErrUnexpectedEOF
			}
			if readErr == nil {
				readErr = replyTestPacket(peer, packet, retSubmit, 0, nil)
			}
			if readErr != nil {
				serverDone <- readErr
				return
			}
		}
		packet, readErr := readTestPacket(peer)
		if readErr != nil {
			serverDone <- readErr
			return
		}
		length := binary.BigEndian.Uint32(packet[24:28])
		if binary.BigEndian.Uint32(packet[16:20]) != 1 || binary.BigEndian.Uint32(packet[32:36]) != 10 || length != uint32(len(wantPCM)) {
			serverDone <- io.ErrUnexpectedEOF
			return
		}
		payload := make([]byte, int(length)+10*16)
		if _, readErr = io.ReadFull(peer, payload); readErr != nil {
			serverDone <- readErr
			return
		}
		if !bytes.Equal(payload[:length], wantPCM) {
			serverDone <- io.ErrUnexpectedEOF
			return
		}
		for i := 0; i < 10; i++ {
			descriptor := payload[len(wantPCM)+i*16:]
			binary.BigEndian.PutUint32(descriptor[0:4], uint32(i*192))
			binary.BigEndian.PutUint32(descriptor[4:8], 192)
			binary.BigEndian.PutUint32(descriptor[8:12], 192)
		}
		var response [48]byte
		binary.BigEndian.PutUint32(response[:4], retSubmit)
		copy(response[4:8], packet[4:8])
		binary.BigEndian.PutUint32(response[24:28], length)
		binary.BigEndian.PutUint32(response[32:36], 10)
		if _, readErr = peer.Write(response[:]); readErr == nil {
			_, readErr = peer.Write(payload[len(wantPCM):])
		}
		serverDone <- readErr
	}()

	ctx, cancel := context.WithCancel(context.Background())
	streamDone := make(chan error, 1)
	go func() {
		streamDone <- SendAudioOutputPCM(ctx, session, report, profile, NewAudioUDPReader(pcmReceiver))
	}()
	if err := <-serverDone; err != nil {
		t.Fatal(err)
	}
	cancel()
	_ = pcmReceiver.Close() // Closing UDP unblocks the stream's pending read.
	if err := <-streamDone; err != nil && err != context.Canceled {
		t.Fatal(err)
	}
}

func TestSendMOTUM4AudioPCMProgramsUAC2AndTransmitsConvertedIsochronousOUT(t *testing.T) {
	client, peer := net.Pipe()
	defer peer.Close()
	report := motuM4TestReport(t)
	session := newSession(client, Device{Bus: 20, Number: 10, Speed: SpeedHigh})
	defer session.Close()
	profile, err := FindAudioProfile(report, AudioOutput)
	if err != nil {
		t.Fatal(err)
	}
	pcm := make([]byte, 480*8)
	for frame := 0; frame < 480; frame++ {
		for channel, value := range []int16{1000, -2000, 3000, -4000} {
			binary.LittleEndian.PutUint16(pcm[frame*8+channel*2:], uint16(value))
		}
	}
	wantFrame := []byte{0x00, 0xe8, 0x03, 0x00, 0x00, 0x30, 0xf8, 0xff,
		0x00, 0xb8, 0x0b, 0x00,
		0x00, 0x60, 0xf0, 0xff}
	wantUSB := bytes.Repeat(wantFrame, 480)
	pcmReceiver, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer pcmReceiver.Close()
	pcmSender, err := net.DialUDP("udp4", nil, pcmReceiver.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	defer pcmSender.Close()
	if _, err := pcmSender.Write(pcm); err != nil {
		t.Fatal(err)
	}
	serverDone := make(chan error, 1)
	go func() {
		setups := [][]byte{
			{0x00, 9, 1, 0, 0, 0, 0, 0},
			{0x21, 1, 0, 1, 0, 1, 4, 0},
			{0x01, 11, 1, 0, 1, 0, 0, 0},
		}
		for i, setup := range setups {
			request, readErr := readTestPacket(peer)
			if readErr != nil {
				serverDone <- readErr
				return
			}
			if !bytes.Equal(request[40:48], setup) {
				serverDone <- fmt.Errorf("UAC2 setup %d = % x, want % x", i, request[40:48], setup)
				return
			}
			if i == 1 {
				var rate [4]byte
				if _, readErr = io.ReadFull(peer, rate[:]); readErr != nil {
					serverDone <- readErr
					return
				}
				if !bytes.Equal(rate[:], []byte{0x80, 0xbb, 0, 0}) {
					serverDone <- fmt.Errorf("UAC2 clock rate = % x, want 80 bb 00 00", rate)
					return
				}
			}
			if i == 1 {
				var response [48]byte
				binary.BigEndian.PutUint32(response[:4], retSubmit)
				copy(response[4:8], request[4:8])
				binary.BigEndian.PutUint32(response[24:28], 4)
				binary.BigEndian.PutUint32(response[32:36], 0xffffffff)
				_, readErr = peer.Write(response[:])
			} else {
				readErr = replyTestPacket(peer, request, retSubmit, 0, nil)
			}
			if readErr != nil {
				serverDone <- readErr
				return
			}
		}
		request, readErr := readTestPacket(peer)
		if readErr != nil {
			serverDone <- readErr
			return
		}
		length := binary.BigEndian.Uint32(request[24:28])
		if binary.BigEndian.Uint32(request[16:20]) != 1 || binary.BigEndian.Uint32(request[32:36]) != 80 ||
			binary.BigEndian.Uint32(request[36:40]) != 1 || length != uint32(len(wantUSB)) {
			serverDone <- fmt.Errorf("unexpected MOTU isochronous header: endpoint=%d packets=%d interval=%d length=%d",
				binary.BigEndian.Uint32(request[16:20]), binary.BigEndian.Uint32(request[32:36]), binary.BigEndian.Uint32(request[36:40]), length)
			return
		}
		payload := make([]byte, int(length)+80*16)
		if _, readErr = io.ReadFull(peer, payload); readErr != nil {
			serverDone <- readErr
			return
		}
		if !bytes.Equal(payload[:length], wantUSB) {
			serverDone <- fmt.Errorf("MOTU USB payload = % x, want % x", payload[:length], wantUSB)
			return
		}
		for i := 0; i < 80; i++ {
			descriptor := payload[len(wantUSB)+i*16:]
			binary.BigEndian.PutUint32(descriptor[0:4], uint32(i*96))
			binary.BigEndian.PutUint32(descriptor[4:8], 96)
			binary.BigEndian.PutUint32(descriptor[8:12], 96)
		}
		var response [48]byte
		binary.BigEndian.PutUint32(response[:4], retSubmit)
		copy(response[4:8], request[4:8])
		binary.BigEndian.PutUint32(response[24:28], length)
		binary.BigEndian.PutUint32(response[32:36], 80)
		if _, readErr = peer.Write(response[:]); readErr == nil {
			_, readErr = peer.Write(payload[len(wantUSB):])
		}
		serverDone <- readErr
	}()

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	streamDone := make(chan error, 1)
	go func() {
		streamDone <- SendAudioOutputPCM(ctx, session, report, profile, NewAudioUDPReader(pcmReceiver))
	}()
	select {
	case err := <-serverDone:
		if err != nil {
			t.Fatal(err)
		}
	case err := <-streamDone:
		t.Fatalf("audio stream stopped before USB/IP completion: %v", err)
	case <-time.After(6 * time.Second):
		t.Fatal("timed out waiting for the MOTU USB/IP transfer")
	}
	cancel()
	_ = pcmReceiver.Close() // Closing UDP unblocks the stream's pending read.
	if err := <-streamDone; err != nil && err != context.Canceled {
		t.Fatal(err)
	}
}
