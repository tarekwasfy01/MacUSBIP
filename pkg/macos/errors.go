// Package macos exposes MacUSBIP's optional native IOUSBHostControllerInterface
// bridge. Native device enumeration requires macOS, cgo, and Apple's restricted
// USB host-controller entitlement with its matching provisioning profile.
package macos

import "errors"

// ErrUnsupported indicates this build cannot use native USB attachment.
var ErrUnsupported = errors.New("native USB attachment requires macOS and CGO_ENABLED=1")
