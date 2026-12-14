package usbipclient

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
)

// AudioUDPReader joins bounded-size UDP PCM callback datagrams into a byte
// stream for isochronous packet framing. Closing conn unblocks a pending Read.
type AudioUDPReader struct {
	conn    *net.UDPConn
	packet  []byte
	pending []byte
	packets uint64
	bytes   uint64
}

func NewAudioUDPReader(conn *net.UDPConn) *AudioUDPReader {
	return &AudioUDPReader{conn: conn, packet: make([]byte, 65535)}
}

func (r *AudioUDPReader) Read(buffer []byte) (int, error) {
	if r == nil || r.conn == nil {
		return 0, fmt.Errorf("audio UDP reader is closed")
	}
	for len(r.pending) == 0 {
		n, _, err := r.conn.ReadFromUDP(r.packet)
		if err != nil {
			return 0, err
		}
		if n == 0 {
			continue
		}
		r.packets++
		r.bytes += uint64(n)
		if r.packets <= 3 || r.packets%100 == 0 {
			nonzero := 0
			for _, value := range r.packet[:n] {
				if value != 0 {
					nonzero++
				}
			}
			fmt.Fprintf(os.Stderr, "USBIP_AUDIO_PCM_RX packets=%d bytes=%d datagram=%d nonzero=%d\n", r.packets, r.bytes, n, nonzero)
		}
		r.pending = r.packet[:n]
	}
	n := copy(buffer, r.pending)
	r.pending = r.pending[n:]
	return n, nil
}

// SendAudioOutputPCM consumes interleaved signed 16-bit PCM at 48 kHz and
// submits one correctly sized isochronous OUT URB per service interval. It
// activates the selected interface before sending audio. EOF ends the stream.
func SendAudioOutputPCM(ctx context.Context, session *Session, report DescriptorReport, profile AudioProfile, source io.Reader) error {
	if profile.Endpoint&0x80 != 0 {
		return fmt.Errorf("audio output requires a USB OUT endpoint")
	}
	if source == nil {
		return fmt.Errorf("missing PCM source")
	}
	if err := ConfigureAudioStream(ctx, session, report, profile); err != nil {
		return err
	}
	return StreamAudioOutputPCM(ctx, session, profile, source)
}

// StreamAudioOutputPCM sends already-configured 48 kHz interleaved PCM to the
// USB audio OUT endpoint until EOF or cancellation.
func StreamAudioOutputPCM(ctx context.Context, session *Session, profile AudioProfile, source io.Reader) error {
	return StreamAudioOutputPCMWithProgress(ctx, session, profile, source, nil)
}

// StreamAudioOutputPCMWithProgress reports the packet and byte counts after
// each successful isochronous OUT batch completion. The callback runs on the
// stream goroutine and must return quickly.
func StreamAudioOutputPCMWithProgress(ctx context.Context, session *Session, profile AudioProfile, source io.Reader, onPacket func(packets, bytes uint64)) error {
	if profile.Endpoint&0x80 != 0 {
		return fmt.Errorf("audio output requires a USB OUT endpoint")
	}
	if source == nil {
		return fmt.Errorf("missing PCM source")
	}
	packetizer, err := NewAudioPacketizer(profile)
	if err != nil {
		return err
	}
	// Bundle about 10 ms of service intervals per USB/IP round trip. High-speed
	// audio devices such as MOTU M4 schedule one isochronous packet every 125 µs;
	// sending one network request per packet would require 8,000 round trips/s.
	batchPackets := 10_000 / int(profile.ServiceMicros)
	if batchPackets < 1 {
		batchPackets = 1
	}
	if batchPackets > 1024 {
		batchPackets = 1024
	}
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		var payload []byte
		packets := make([]IsoPacket, 0, batchPackets)
		eof := false
		for len(packets) < batchPackets {
			length, packetErr := packetizer.NextPacketBytes()
			if packetErr != nil {
				return packetErr
			}
			packet := make([]byte, length)
			readErr := readHALPCMChannels(source, packet, 4, profile.Channels, profile.SubslotBytes, profile.BitResolution)
			if readErr != nil {
				if ctx.Err() != nil {
					return ctx.Err()
				}
				if errors.Is(readErr, io.EOF) && len(packets) == 0 {
					return nil
				}
				if errors.Is(readErr, io.EOF) {
					eof = true
					break
				}
				return fmt.Errorf("read PCM for next USB audio packet: %w", readErr)
			}
			packets = append(packets, IsoPacket{Offset: uint32(len(payload)), Length: uint32(length)})
			payload = append(payload, packet...)
		}
		completion, err := session.IsochronousTransferDetailed(ctx, uint32(profile.Endpoint&0x0f), false,
			payload, uint32(len(payload)), 0, profile.USBIPInterval, packets)
		if err != nil {
			return fmt.Errorf("send USB audio isochronous OUT batch: %w", err)
		}
		if completion.ActualLength != uint32(len(payload)) || len(completion.IsoPackets) != len(packets) {
			return fmt.Errorf("short USB audio batch: requested=%d actual=%d packets=%+v", len(payload), completion.ActualLength, completion.IsoPackets)
		}
		for i, packet := range completion.IsoPackets {
			if packet.Status != 0 || packet.ActualLength != packets[i].Length {
				return fmt.Errorf("short USB audio packet %d: requested=%d actual=%d status=%d", i, packets[i].Length, packet.ActualLength, packet.Status)
			}
		}
		if onPacket != nil {
			onPacket(uint64(len(packets)), uint64(len(payload)))
		}
		if eof {
			return nil
		}
	}
}

// StreamAudioInputPCM receives USB isochronous IN packets and forwards
// interleaved S16 PCM to the HAL microphone socket. Packet data is decoded
// separately so short packets do not shift subsequent channel boundaries.
func StreamAudioInputPCM(ctx context.Context, session *Session, profile AudioProfile, destination *net.UDPConn, onPacket func(packets, bytes uint64)) error {
	if profile.Endpoint&0x80 == 0 {
		return fmt.Errorf("audio input requires a USB IN endpoint")
	}
	if session == nil || destination == nil {
		return fmt.Errorf("missing USB session or HAL audio destination")
	}
	packetizer, err := NewAudioPacketizer(profile)
	if err != nil {
		return err
	}
	batchPackets := 10_000 / int(profile.ServiceMicros)
	if batchPackets < 1 {
		batchPackets = 1
	}
	if batchPackets > 1024 {
		batchPackets = 1024
	}
	var packetCount, byteCount uint64
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		packets := make([]IsoPacket, 0, batchPackets)
		var total uint32
		for len(packets) < batchPackets {
			n, err := packetizer.NextPacketBytes()
			if err != nil {
				return err
			}
			packets = append(packets, IsoPacket{Offset: total, Length: uint32(n)})
			total += uint32(n)
		}
		completion, err := session.IsochronousTransferDetailed(ctx, uint32(profile.Endpoint&0x0f), true, nil, total, 0, profile.USBIPInterval, packets)
		if err != nil {
			return fmt.Errorf("receive USB audio isochronous IN batch: %w", err)
		}
		cursor := 0
		pcm := make([]byte, 0, int(total)/int(profile.SubslotBytes)*2)
		for i, packet := range completion.IsoPackets {
			if packet.Status != 0 {
				return fmt.Errorf("USB audio IN packet %d failed with status %d", i, packet.Status)
			}
			end := cursor + int(packet.ActualLength)
			if end > len(completion.Data) {
				return fmt.Errorf("USB audio IN packet data is truncated")
			}
			if packet.ActualLength != 0 {
				decoded, decodeErr := decodeUSBPCMToS16(completion.Data[cursor:end], profile)
				if decodeErr != nil {
					return fmt.Errorf("decode USB audio IN packet %d: %w", i, decodeErr)
				}
				pcm = append(pcm, decoded...)
			}
			cursor = end
		}
		if cursor != len(completion.Data) {
			return fmt.Errorf("USB audio IN data length mismatch: consumed=%d actual=%d", cursor, len(completion.Data))
		}
		// One UDP datagram per batch preserves frame alignment and avoids
		// blocking Core Audio's realtime callback.
		if len(pcm) != 0 {
			if _, err := destination.Write(pcm); err != nil {
				return fmt.Errorf("forward USB audio to HAL: %w", err)
			}
		}
		packetCount += uint64(len(packets))
		byteCount += uint64(len(pcm))
		if onPacket != nil {
			onPacket(uint64(len(packets)), uint64(len(pcm)))
		}
	}
}

func decodeUSBPCMToS16(data []byte, profile AudioProfile) ([]byte, error) {
	frameBytes := int(profile.Channels) * int(profile.SubslotBytes)
	if frameBytes == 0 || len(data)%frameBytes != 0 {
		return nil, fmt.Errorf("unaligned PCM payload: %d bytes for %d-byte frame", len(data), frameBytes)
	}
	out := make([]byte, len(data)/int(profile.SubslotBytes)*2)
	for offset, dst := 0, 0; offset < len(data); offset, dst = offset+int(profile.SubslotBytes), dst+2 {
		var raw uint32
		for n := int(profile.SubslotBytes) - 1; n >= 0; n-- {
			raw = raw<<8 | uint32(data[offset+n])
		}
		signed := int32(raw)
		// USB Audio Class 24-bit samples in a 4-byte subslot are
		// left-aligned (the low byte is padding); 3-byte samples are
		// naturally packed and need sign extension from bit 23.
		if profile.SubslotBytes == 4 && profile.BitResolution < 32 {
			signed >>= 32 - profile.BitResolution
		} else if profile.SubslotBytes*8 > profile.BitResolution {
			shift := uint(profile.SubslotBytes*8 - profile.BitResolution)
			signed = int32(raw<<shift) >> shift
		}
		if profile.BitResolution > 16 {
			signed >>= profile.BitResolution - 16
		} else if profile.BitResolution < 16 {
			signed <<= 16 - profile.BitResolution
		}
		binary.LittleEndian.PutUint16(out[dst:dst+2], uint16(int16(signed)))
	}
	return out, nil
}

func readHALPCMFrame(source io.Reader, target []byte, targetChannels uint8) error {
	return readHALPCMFrameFormat(source, target, targetChannels, 2, 16)
}

// readHALPCMFrameFormat converts the virtual HAL's interleaved stereo S16
// frames to the channel count and PCM container described by the USB endpoint.
// Four-channel outputs receive L/R on channels 1/2 and a duplicate on 3/4.
func readHALPCMFrameFormat(source io.Reader, target []byte, targetChannels, subslotBytes, bitResolution uint8) error {
	return readHALPCMChannels(source, target, 2, targetChannels, subslotBytes, bitResolution)
}

// readHALPCMChannels maps interleaved S16 source channels into a USB PCM
// endpoint. The four-channel HAL layout maps channel-for-channel when possible.
func readHALPCMChannels(source io.Reader, target []byte, sourceChannels, targetChannels, subslotBytes, bitResolution uint8) error {
	if source == nil || targetChannels == 0 || targetChannels > 4 ||
		sourceChannels == 0 || sourceChannels > 4 ||
		(subslotBytes != 2 && subslotBytes != 3 && subslotBytes != 4) ||
		bitResolution < 16 || bitResolution > subslotBytes*8 {
		return fmt.Errorf("unsupported USB audio PCM format: channels=%d subslot=%d bits=%d", targetChannels, subslotBytes, bitResolution)
	}
	bytesPerFrame := int(targetChannels) * int(subslotBytes)
	if len(target)%bytesPerFrame != 0 {
		return fmt.Errorf("USB audio packet is not aligned to a PCM frame")
	}
	frames := len(target) / bytesPerFrame
	pcm := make([]byte, frames*int(sourceChannels)*2)
	if _, err := io.ReadFull(source, pcm); err != nil {
		return err
	}
	for frame := 0; frame < frames; frame++ {
		samples := make([]int16, sourceChannels)
		for channel := range samples {
			offset := (frame*int(sourceChannels) + channel) * 2
			samples[channel] = int16(binary.LittleEndian.Uint16(pcm[offset : offset+2]))
		}
		for channel := 0; channel < int(targetChannels); channel++ {
			var sample int16
			if targetChannels == 1 {
				var sum int32
				for _, value := range samples {
					sum += int32(value)
				}
				sample = int16(sum / int32(len(samples)))
			} else if channel < len(samples) {
				sample = samples[channel]
			} else {
				sample = samples[channel%len(samples)]
			}
			// HAL PCM is S16. Scale it into the significant bits of the
			// device's signed PCM value, then write the little-endian subslot.
			encoded := int64(sample) << (bitResolution - 16)
			dst := frame*bytesPerFrame + channel*int(subslotBytes)
			for byteIndex := 0; byteIndex < int(subslotBytes); byteIndex++ {
				target[dst+byteIndex] = byte(uint64(encoded) >> (8 * byteIndex))
			}
		}
	}
	return nil
}
