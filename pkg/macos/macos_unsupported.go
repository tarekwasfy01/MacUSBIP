//go:build !darwin || !cgo

// The fallback keeps the public API shape on systems without native attachment.
package macos

import (
	"context"

	"github.com/tarekwasfy01/MacUSBIP/pkg/usbip"
)

// Runtime is an unavailable placeholder on unsupported platforms.
type Runtime struct{}

// RuntimeEvent describes a native virtual-controller lifecycle event.
type RuntimeEvent struct {
	Type     string `json:"type"`
	Endpoint uint8  `json:"endpoint"`
	Command  uint8  `json:"command,omitempty"`
	Status   uint8  `json:"status,omitempty"`
}

// ProbeResult is a portable representation of the native capability probe.
type ProbeResult struct {
	ControllerCreated     bool   `json:"controllerCreated"`
	ProbeOnly             bool   `json:"probeOnly"`
	SerialPortsCreated    bool   `json:"serialPortsCreated"`
	RequiredEntitlement   string `json:"requiredEntitlement"`
	ErrorDomain           string `json:"errorDomain,omitempty"`
	ErrorCode             int64  `json:"errorCode,omitempty"`
	ErrorCodeName         string `json:"errorCodeName,omitempty"`
	Error                 string `json:"error,omitempty"`
	FailureReason         string `json:"failureReason,omitempty"`
	DebugDescription      string `json:"debugDescription,omitempty"`
	UnderlyingErrorDomain string `json:"underlyingErrorDomain,omitempty"`
	UnderlyingErrorCode   int64  `json:"underlyingErrorCode,omitempty"`
	UnderlyingError       string `json:"underlyingError,omitempty"`
}

// Probe reports that native attachment is unavailable on this build.
func Probe() (ProbeResult, error) { return ProbeResult{}, ErrUnsupported }

// StartImportedDevice is unavailable outside macOS+cgo builds.
func StartImportedDevice(_ context.Context, _, _ string) (*Runtime, usbip.DescriptorReport, error) {
	return nil, usbip.DescriptorReport{}, ErrUnsupported
}

// StartImportedDevices is unavailable outside macOS+cgo builds.
func StartImportedDevices(_ context.Context, _ string, _ []string) ([]*Runtime, []usbip.DescriptorReport, error) {
	return nil, nil, ErrUnsupported
}

// WaitForDeviceReady reports that native attachment is unavailable.
func (*Runtime) WaitForDeviceReady(context.Context) error { return ErrUnsupported }

// Close reports that native attachment is unavailable.
func (*Runtime) Close() error { return ErrUnsupported }

// Events returns a closed channel because no native runtime can be created.
func (*Runtime) Events() <-chan RuntimeEvent {
	events := make(chan RuntimeEvent)
	close(events)
	return events
}
