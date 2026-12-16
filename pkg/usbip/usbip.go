// Package usbip exposes MacUSBIP's USB/IP client, transfer, descriptor,
// attachment-planning, and USB Audio Class APIs for Go applications.
//
// This package implements the client side of USB/IP. It imports devices from
// an existing USB/IP server; it does not export locally attached USB devices.
package usbip

import (
	"context"
	"io"
	"net"

	"github.com/tarekwasfy01/MacUSBIP/internal/usbipclient"
)

// Device describes a device returned by USB/IP DEVLIST or IMPORT.
type Device = usbipclient.Device

// Session owns an imported USB/IP connection and dispatches concurrent URBs.
type Session = usbipclient.Session

// TransferCompletion preserves returned bytes, actual length, and isochronous
// frame status from the USB/IP server.
type TransferCompletion = usbipclient.TransferCompletion

// IsoPacket describes one USB/IP isochronous frame.
type IsoPacket = usbipclient.IsoPacket

// DescriptorReport contains the imported device and its standard descriptors.
type DescriptorReport = usbipclient.DescriptorReport

// AttachmentPlan is a validated view of a USB configuration and its endpoints.
type AttachmentPlan = usbipclient.AttachmentPlan

// InterfacePlan describes one interface alternate setting.
type InterfacePlan = usbipclient.InterfacePlan

// EndpointPlan describes one endpoint and its service interval.
type EndpointPlan = usbipclient.EndpointPlan

// DeviceBridge routes a virtual host-controller's requests to a USB/IP session.
type DeviceBridge = usbipclient.DeviceBridge

// USBTransferError preserves a Linux USB/IP transfer status.
type USBTransferError = usbipclient.USBTransferError

// USBStatusClass categorizes a USB/IP transfer status.
type USBStatusClass = usbipclient.USBStatusClass

// AudioDirection selects device capture or playback.
type AudioDirection = usbipclient.AudioDirection

// AudioProfile describes a supported USB Audio Class streaming alternate setting.
type AudioProfile = usbipclient.AudioProfile

// AudioPacketizer calculates service-interval PCM packet sizes at 48 kHz.
type AudioPacketizer = usbipclient.AudioPacketizer

// AudioUDPReader reads packetized PCM datagrams from a local UDP relay.
type AudioUDPReader = usbipclient.AudioUDPReader

const (
	SpeedUnknown   = usbipclient.SpeedUnknown
	SpeedLow       = usbipclient.SpeedLow
	SpeedFull      = usbipclient.SpeedFull
	SpeedHigh      = usbipclient.SpeedHigh
	SpeedWireless  = usbipclient.SpeedWireless
	SpeedSuper     = usbipclient.SpeedSuper
	SpeedSuperPlus = usbipclient.SpeedSuperPlus

	AudioInput  = usbipclient.AudioInput
	AudioOutput = usbipclient.AudioOutput

	USBStatusSuccess       = usbipclient.USBStatusSuccess
	USBStatusTransaction   = usbipclient.USBStatusTransaction
	USBStatusStall         = usbipclient.USBStatusStall
	USBStatusTimeout       = usbipclient.USBStatusTimeout
	USBStatusOffline       = usbipclient.USBStatusOffline
	USBStatusProtocol      = usbipclient.USBStatusProtocol
	USBStatusOverrun       = usbipclient.USBStatusOverrun
	USBStatusResources     = usbipclient.USBStatusResources
	USBStatusArgument      = usbipclient.USBStatusArgument
	USBStatusCanceled      = usbipclient.USBStatusCanceled
	USBStatusShortTransfer = usbipclient.USBStatusShortTransfer
)

// ErrSessionClosed is returned after a session is closed or its connection fails.
var ErrSessionClosed = usbipclient.ErrSessionClosed

// List requests the remote server's exported-device list at address,
// conventionally host:port (port 3240).
func List(ctx context.Context, address string) ([]Device, error) {
	return usbipclient.List(ctx, address)
}

// Import claims one exported bus ID and opens a transfer session.
func Import(ctx context.Context, address, busID string) (*Session, error) {
	return usbipclient.Import(ctx, address, busID)
}

// NewDeviceBridge creates a bridge from an imported session and inspected USB
// descriptors. It forwards standard, bulk, interrupt and isochronous requests.
func NewDeviceBridge(session *Session, report DescriptorReport) (*DeviceBridge, error) {
	return usbipclient.NewDeviceBridge(session, report)
}

// FindAudioProfile selects the first supported USB Audio Class profile in the
// requested direction.
func FindAudioProfile(report DescriptorReport, direction AudioDirection) (AudioProfile, error) {
	return usbipclient.FindAudioProfile(report, direction)
}

// ConfigureAudioStream activates one USB Audio Class stream.
func ConfigureAudioStream(ctx context.Context, session *Session, report DescriptorReport, profile AudioProfile) error {
	return usbipclient.ConfigureAudioStream(ctx, session, report, profile)
}

// ConfigureAudioStreams configures a device once and activates all selected
// streaming interfaces, including full-duplex input and output.
func ConfigureAudioStreams(ctx context.Context, session *Session, report DescriptorReport, profiles ...AudioProfile) error {
	return usbipclient.ConfigureAudioStreams(ctx, session, report, profiles...)
}

// NewAudioPacketizer creates a 48 kHz PCM packetizer for a validated profile.
func NewAudioPacketizer(profile AudioProfile) (*AudioPacketizer, error) {
	return usbipclient.NewAudioPacketizer(profile)
}

// NewAudioUDPReader reads one PCM payload per UDP datagram.
func NewAudioUDPReader(conn *net.UDPConn) *AudioUDPReader {
	return usbipclient.NewAudioUDPReader(conn)
}

// SendAudioOutputPCM configures and streams PCM to a device output endpoint.
func SendAudioOutputPCM(ctx context.Context, session *Session, report DescriptorReport, profile AudioProfile, source io.Reader) error {
	return usbipclient.SendAudioOutputPCM(ctx, session, report, profile, source)
}

// StreamAudioOutputPCM sends PCM to an already configured output interface.
func StreamAudioOutputPCM(ctx context.Context, session *Session, profile AudioProfile, source io.Reader) error {
	return usbipclient.StreamAudioOutputPCM(ctx, session, profile, source)
}

// StreamAudioOutputPCMWithProgress streams PCM and reports completed packets.
func StreamAudioOutputPCMWithProgress(ctx context.Context, session *Session, profile AudioProfile, source io.Reader, onPacket func(packets, bytes uint64)) error {
	return usbipclient.StreamAudioOutputPCMWithProgress(ctx, session, profile, source, onPacket)
}

// StreamAudioInputPCM receives PCM from the device and writes UDP datagrams.
func StreamAudioInputPCM(ctx context.Context, session *Session, profile AudioProfile, destination *net.UDPConn, onPacket func(packets, bytes uint64)) error {
	return usbipclient.StreamAudioInputPCM(ctx, session, profile, destination, onPacket)
}

// DefaultControlPacketField returns bMaxPacketSize0 for a USB speed value.
func DefaultControlPacketField(speed uint32) uint8 {
	return usbipclient.DefaultControlPacketField(speed)
}

// ClassifyUSBStatus categorizes a Linux USB/IP status code.
func ClassifyUSBStatus(status int32) USBStatusClass {
	return usbipclient.ClassifyUSBStatus(status)
}
