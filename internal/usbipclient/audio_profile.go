package usbipclient

import (
	"context"
	"encoding/binary"
	"encoding/hex"
	"fmt"
)

type AudioDirection string

const (
	AudioInput  AudioDirection = "input"  // USB device microphone -> app/HAL input
	AudioOutput AudioDirection = "output" // app/HAL output -> USB device speaker
)

// AudioProfile is the subset of a USB Audio Class streaming alternate setting
// needed to configure and schedule PCM isochronous packets.
type AudioProfile struct {
	UACVersion            uint8
	InterfaceNumber       uint8
	Alternate             uint8
	Endpoint              uint8
	AudioControlInterface uint8
	ClockSourceID         uint8
	MaxPacket             uint16
	Transactions          uint8
	USBIPInterval         uint32
	ServiceMicros         uint32
	Channels              uint8
	SubslotBytes          uint8
	BitResolution         uint8
	SampleRates           []uint32
	FrequencyControl      bool
	ClockFrequencyControl bool
}

// AudioPacketizer computes the PCM payload size for each service interval.
// High-speed 48 kHz streams can alternate packet sizes when an interval is
// shorter than 1 ms, so a constant packet size is not safe.
type AudioPacketizer struct {
	profile   AudioProfile
	remainder uint64
}

func NewAudioPacketizer(profile AudioProfile) (*AudioPacketizer, error) {
	if profile.ServiceMicros == 0 || profile.Channels == 0 || profile.SubslotBytes == 0 ||
		profile.MaxPacket == 0 || profile.Transactions == 0 {
		return nil, fmt.Errorf("invalid USB audio packet profile")
	}
	if !containsRate(profile.SampleRates, 48000) {
		return nil, fmt.Errorf("audio profile does not support 48 kHz")
	}
	return &AudioPacketizer{profile: profile}, nil
}

// NextPacketBytes returns the next interval's PCM payload size.
func (p *AudioPacketizer) NextPacketBytes() (int, error) {
	if p == nil {
		return 0, fmt.Errorf("nil USB audio packetizer")
	}
	framesNumerator := uint64(48000)*uint64(p.profile.ServiceMicros) + p.remainder
	frames := framesNumerator / 1_000_000
	p.remainder = framesNumerator % 1_000_000
	if frames == 0 {
		return 0, fmt.Errorf("service interval is too short to carry a 48 kHz sample frame")
	}
	bytes := frames * uint64(p.profile.Channels) * uint64(p.profile.SubslotBytes)
	capacity := uint64(p.profile.MaxPacket) * uint64(p.profile.Transactions)
	if bytes > capacity {
		return 0, fmt.Errorf("PCM packet size %d exceeds endpoint capacity %d", bytes, capacity)
	}
	return int(bytes), nil
}

// ConfigureAudioStream performs the standard USB audio requests needed to
// activate a selected streaming alternate setting.
func ConfigureAudioStream(ctx context.Context, session *Session, report DescriptorReport, profile AudioProfile) error {
	return configureAudioStreams(ctx, session, report, []AudioProfile{profile})
}

// ConfigureAudioStreams configures one USB configuration and then activates
// every requested streaming interface. This avoids resetting the first
// direction when a full-duplex device has separate input and output interfaces.
func ConfigureAudioStreams(ctx context.Context, session *Session, report DescriptorReport, profiles ...AudioProfile) error {
	return configureAudioStreams(ctx, session, report, profiles)
}

func configureAudioStreams(ctx context.Context, session *Session, report DescriptorReport, profiles []AudioProfile) error {
	if session == nil || len(profiles) == 0 {
		return fmt.Errorf("invalid USB audio stream selection")
	}
	for _, profile := range profiles {
		if profile.Alternate == 0 {
			return fmt.Errorf("invalid USB audio stream selection")
		}
	}
	configuration, err := hex.DecodeString(report.ConfigurationDescriptor)
	if err != nil || len(configuration) < 9 || configuration[1] != 2 || configuration[0] < 9 {
		return fmt.Errorf("invalid USB audio configuration descriptor")
	}
	if configuration[5] == 0 {
		return fmt.Errorf("USB audio configuration value is zero")
	}
	setConfiguration := [8]byte{0x00, 9, configuration[5], 0, 0, 0, 0, 0}
	if _, err := session.Transfer(ctx, 0, false, setConfiguration, nil, 0); err != nil {
		return fmt.Errorf("set USB audio configuration: %w", err)
	}
	profile := profiles[0]
	if profile.UACVersion == 2 && profile.ClockFrequencyControl {
		// UAC2 sampling frequency belongs to the Clock Source entity, not the
		// streaming endpoint. wIndex combines entity ID and AC interface number.
		// UAC2 entity requests encode wIndex as (entity ID << 8) | interface
		// number. The setup packet stores wIndex little-endian, so the interface
		// number is byte 4 and the clock-source ID is byte 5.
		setup := [8]byte{0x21, 1, 0, 1, profile.AudioControlInterface, profile.ClockSourceID, 4, 0}
		if _, err := session.Transfer(ctx, 0, false, setup, []byte{0x80, 0xbb, 0, 0}, 4); err != nil {
			return fmt.Errorf("set UAC2 clock-source sample rate to 48000 Hz: %w", err)
		}
	}
	for _, profile := range profiles {
		setInterface := [8]byte{0x01, 11, profile.Alternate, 0, profile.InterfaceNumber, 0, 0, 0}
		if _, err := session.Transfer(ctx, 0, false, setInterface, nil, 0); err != nil {
			return fmt.Errorf("select USB audio interface %d alternate %d: %w", profile.InterfaceNumber, profile.Alternate, err)
		}
		if profile.UACVersion == 1 && profile.FrequencyControl {
			setup := [8]byte{0x22, 1, 0, 1, profile.Endpoint, 0, 3, 0}
			if _, err := session.Transfer(ctx, 0, false, setup, []byte{0x80, 0xbb, 0}, 3); err != nil {
				return fmt.Errorf("set USB audio sample rate to 48000 Hz: %w", err)
			}
		}
	}
	return nil
}

// FindAudioProfile selects a supported PCM alternate setting that can run at
// 48 kHz. UAC1 rates come from FORMAT_TYPE descriptors; UAC2 rates are set
// through a Clock Source entity when its frequency control is writable.
func FindAudioProfile(report DescriptorReport, direction AudioDirection) (AudioProfile, error) {
	var zero AudioProfile
	if direction != AudioInput && direction != AudioOutput {
		return zero, fmt.Errorf("invalid USB audio direction %q", direction)
	}
	configuration, err := hex.DecodeString(report.ConfigurationDescriptor)
	if err != nil || len(configuration) < 9 {
		return zero, fmt.Errorf("invalid audio configuration descriptor")
	}
	var intf, alternate, subclass, protocol uint8
	var audioControlInterface, clockSourceID uint8
	var clockFrequencyControl bool
	var uacVersion uint8
	var isStreaming, hasFormat, streamFormatValid bool
	var channels, subslot, resolution uint8
	var rates []uint32
	var profile *AudioProfile
	var currentProfile *AudioProfile
	for offset := 0; offset < len(configuration); {
		if len(configuration)-offset < 2 {
			return zero, fmt.Errorf("truncated audio descriptor")
		}
		length := int(configuration[offset])
		if length < 2 || offset+length > len(configuration) {
			return zero, fmt.Errorf("invalid audio descriptor length")
		}
		d := configuration[offset : offset+length]
		switch d[1] {
		case 4:
			if len(d) < 9 {
				return zero, fmt.Errorf("short audio interface descriptor")
			}
			intf, alternate, subclass, protocol = d[2], d[3], d[6], d[7]
			isStreaming = d[5] == 1 && d[6] == 2
			if d[5] == 1 && subclass == 1 {
				audioControlInterface = intf
				uacVersion = 1
				if protocol == 0x20 {
					uacVersion = 2
				}
			} else if d[5] == 1 && subclass == 2 {
				uacVersion = 1
				if protocol == 0x20 {
					uacVersion = 2
				}
			}
			hasFormat, streamFormatValid, channels, subslot, resolution, rates = false, false, 0, 0, 0, nil
			currentProfile = nil
		case 0x24:
			if isStreaming {
				if uacVersion == 2 && protocol == 0x20 {
					switch {
					case len(d) >= 16 && d[2] == 1: // AS_GENERAL
						formats := binary.LittleEndian.Uint32(d[6:10])
						channels = d[10]
						streamFormatValid = d[5] == 1 && formats&1 != 0 && (channels == 1 || channels == 2 || channels == 4)
					case len(d) >= 6 && d[2] == 2 && d[3] == 1: // FORMAT_TYPE_I
						subslot, resolution = d[4], d[5]
						hasFormat = streamFormatValid && supportedPCMFormat(subslot, resolution)
					}
				} else if len(d) >= 7 && d[2] == 1 { // UAC1 AS_GENERAL
					streamFormatValid = binary.LittleEndian.Uint16(d[5:7]) == 1
				} else if len(d) >= 8 && d[2] == 2 && d[3] == 1 { // UAC1 FORMAT_TYPE_I
					channels, subslot, resolution = d[4], d[5], d[6]
					count := int(d[7])
					if len(d) < 8+count*3 {
						return zero, fmt.Errorf("truncated UAC1 sample-rate list")
					}
					rates = make([]uint32, 0, count)
					for i := 0; i < count; i++ {
						base := 8 + i*3
						rate := uint32(d[base]) | uint32(d[base+1])<<8 | uint32(d[base+2])<<16
						rates = append(rates, rate)
					}
					hasFormat = streamFormatValid && (channels == 1 || channels == 2) && subslot == 2 && resolution == 16
				}
			} else if subclass == 1 && protocol == 0x20 && len(d) >= 8 && d[2] == 0x0a {
				// UAC2 Clock Source descriptor: entity ID at byte 3 and the
				// Sampling Frequency Control access bits at byte 5.
				clockSourceID = d[3]
				clockFrequencyControl = d[5]&3 == 3
			}
		case 0x25:
			if currentProfile != nil && len(d) >= 4 && d[2] == 1 {
				currentProfile.FrequencyControl = d[3]&1 != 0
			}
		case 5:
			if !isStreaming || alternate == 0 || !hasFormat || len(d) < 7 {
				break
			}
			address, attributes := d[2], d[3]
			usage := attributes & 0x30
			implicitFeedbackInput := direction == AudioInput && usage == 0x20
			if attributes&3 != 1 || (usage != 0 && !implicitFeedbackInput) {
				break
			} // data endpoint; UAC2 may encode microphone input with implicit feedback usage.
			if direction == AudioInput && address&0x80 == 0 || direction == AudioOutput && address&0x80 != 0 {
				break
			}
			if uacVersion == 2 && protocol == 0x20 {
				if clockSourceID == 0 || !clockFrequencyControl {
					break
				}
				rates = []uint32{48000}
			} else if !containsRate(rates, 48000) {
				break
			}
			rawMaxPacket := binary.LittleEndian.Uint16(d[4:6])
			maxPacket := rawMaxPacket & 0x7ff
			transactions := uint8(1)
			interval := uint32(d[6])
			serviceMicros := uint32(0)
			switch report.Device.Speed {
			case SpeedFull:
				if interval == 0 || interval > 16 || rawMaxPacket != maxPacket {
					break
				}
				serviceMicros = interval * 1000
			case SpeedHigh:
				multiplier := (rawMaxPacket >> 11) & 3
				if interval == 0 || interval > 16 || rawMaxPacket&0xe000 != 0 || multiplier == 3 {
					break
				}
				transactions = uint8(multiplier + 1)
				serviceMicros = 125 << (interval - 1)
				interval = 1 << (interval - 1)
			default:
				break
			}
			if serviceMicros == 0 || maxPacket == 0 {
				break
			}
			frames := (48000*serviceMicros + 999999) / 1000000
			if frames*uint32(channels)*uint32(subslot) > uint32(maxPacket)*uint32(transactions) {
				break
			}
			candidate := &AudioProfile{
				UACVersion:      uacVersion,
				InterfaceNumber: intf, Alternate: alternate, Endpoint: address,
				AudioControlInterface: audioControlInterface, ClockSourceID: clockSourceID,
				MaxPacket: maxPacket, Transactions: transactions,
				USBIPInterval: interval, ServiceMicros: serviceMicros,
				Channels: channels, SubslotBytes: subslot, BitResolution: resolution,
				SampleRates:      append([]uint32(nil), rates...),
				FrequencyControl: false, ClockFrequencyControl: clockFrequencyControl,
			}
			currentProfile = candidate
			if profile == nil {
				profile = currentProfile
			}
		}
		offset += length
	}
	if profile == nil {
		return zero, fmt.Errorf("no supported UAC1/UAC2 isochronous PCM endpoint supports 48 kHz in the requested direction")
	}
	return *profile, nil
}

func supportedPCMFormat(subslot, resolution uint8) bool {
	return (subslot == 2 && resolution == 16) ||
		(subslot == 3 && resolution == 24) ||
		(subslot == 4 && (resolution == 24 || resolution == 32))
}

func containsRate(rates []uint32, wanted uint32) bool {
	for _, rate := range rates {
		if rate == wanted {
			return true
		}
	}
	return false
}
