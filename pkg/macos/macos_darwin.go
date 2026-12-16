//go:build darwin && cgo

// The native implementation is compiled only for macOS+cgo builds.
package macos

import (
	"context"

	"github.com/tarekwasfy01/MacUSBIP/internal/machost"
	"github.com/tarekwasfy01/MacUSBIP/pkg/usbip"
)

// Runtime owns an imported USB/IP session and the native virtual host controller.
type Runtime = machost.Runtime

// RuntimeEvent describes a native virtual-controller lifecycle event.
type RuntimeEvent = machost.RuntimeEvent

// ProbeResult contains the native controller capability probe result.
type ProbeResult = machost.ProbeResult

// Probe checks whether the native USB host controller can be initialized. It
// does not attach or claim a remote device.
func Probe() (ProbeResult, error) { return machost.Probe() }

// StartImportedDevice imports one remote USB device and asks macOS to enumerate
// it on a virtual host-controller port. Readiness is awaited before success.
func StartImportedDevice(ctx context.Context, address, busID string) (*Runtime, usbip.DescriptorReport, error) {
	return machost.StartImportedDevice(ctx, address, busID)
}

// StartImportedDevices imports multiple remote devices under one native
// controller and returns only after all of them finish initial enumeration.
func StartImportedDevices(ctx context.Context, address string, busIDs []string) ([]*Runtime, []usbip.DescriptorReport, error) {
	return machost.StartImportedDevices(ctx, address, busIDs)
}
