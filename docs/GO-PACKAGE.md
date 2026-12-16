# Go SDK

MacUSBIP publishes Go APIs from the repository module:

```text
github.com/tarekwasfy01/MacUSBIP/pkg/usbip
github.com/tarekwasfy01/MacUSBIP/pkg/macos
github.com/tarekwasfy01/MacUSBIP/pkg/installer
```

The source requires Go 1.21 or newer. For secure production builds, use a currently supported Go release. Until this branch is merged and version-tagged, add it by branch name:

```sh
go get github.com/tarekwasfy01/MacUSBIP/pkg/usbip@go-package
go get github.com/tarekwasfy01/MacUSBIP/pkg/macos@go-package
go get github.com/tarekwasfy01/MacUSBIP/pkg/installer@go-package
```

## Scope

`pkg/usbip` exposes the project's Go USB/IP **client** and transfer engine. It can discover exports through `List`, import a device, inspect its descriptors, issue transfers, route a virtual host-controller through `DeviceBridge`, and use the UAC audio helpers.

The USB/IP export server in MacUSBIP is implemented in Swift under `Server/usbipd-peer`; there is no Go host server in the source tree. This SDK does not reimplement or wrap that Swift server. Use the MacUSBIP app's sharing controls and installed helper to export local devices.

`pkg/macos` exposes the existing Go/cgo bridge to Apple's IOUSBHostControllerInterface. Device enumeration is available only on macOS with cgo, Apple's authorized USB host-controller entitlement, and a matching provisioning profile. A normal third-party Go executable will not inherit MacUSBIP's signed app entitlement from importing the package.

`pkg/installer` embeds the exact MacUSBIP 0.1.58 release PKG inside a ZIP. It checks pinned SHA-256 digests and never unpacks or re-signs the app bundle. Apple Installer receives the unchanged PKG and performs installation and operating-system security checks.

## Client example

```go
package main

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/tarekwasfy01/MacUSBIP/pkg/usbip"
)

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()

	address := "192.168.1.20:3240"
	devices, err := usbip.List(ctx, address)
	if err != nil {
		log.Fatal(err)
	}
	for _, device := range devices {
		fmt.Printf("%s %04x:%04x\n", device.BusID, device.Vendor, device.Product)
	}
	if len(devices) == 0 {
		return
	}

	session, err := usbip.Import(ctx, address, devices[0].BusID)
	if err != nil {
		log.Fatal(err)
	}
	defer session.Close()

	report, err := session.Inspect(ctx)
	if err != nil {
		log.Fatal(err)
	}
	plan, err := report.Plan()
	if err != nil {
		log.Fatal(err)
	}
	fmt.Printf("%s: %d interfaces, %d endpoints\n", report.ProductName, report.InterfaceCount, len(plan.Endpoints))

	bridge, err := usbip.NewDeviceBridge(session, report)
	if err != nil {
		log.Fatal(err)
	}
	_ = bridge // Feed bridge operations from a virtual host-controller or test harness.
}
```

## Public `usbip` API

### Management and session lifecycle

- `List(ctx, address) ([]Device, error)` retrieves USB/IP DEVLIST.
- `Import(ctx, address, busID) (*Session, error)` claims an exported device and opens its transfer session.
- `Session.Close() error` cancels outstanding requests and closes the session.
- `Session.Inspect(ctx) (DescriptorReport, error)` reads and validates standard descriptors.
- `DescriptorReport.Plan() (AttachmentPlan, error)` validates and describes interfaces and endpoints.

`Session.Device` contains the imported USB identity. A `Session` supports multiple concurrent transfers and dispatches replies by sequence number. For OUT requests, `out` must contain exactly `length` bytes. For IN requests, `out` is empty and `length` is the response capacity. The eight-byte `setup` field contains the USB control setup packet; it is ignored for non-control endpoints. Keep a session open while requests are in flight; closing it terminates outstanding work.

`Device` exposes `Path`, `BusID`, `Bus`, `Number`, `Speed`, `Vendor`, `Product`, and interface-class records. Treat `Session.Device` as immutable for the session lifetime. `DescriptorReport` returns the device, device/configuration descriptors as hex, interface/endpoint counts, optional manufacturer/product strings, and mass-storage fallback information. `AttachmentPlan` contains parsed `InterfacePlan` and `EndpointPlan` entries.

### USB transfers

- `Session.Transfer(ctx, endpoint, in, setup, out, length)` sends a control, bulk, or interrupt request and returns data.
- `Session.TransferDetailed(ctx, endpoint, in, setup, out, length)` returns `TransferCompletion`, including actual length and data.
- `Session.TransferDetailedWithInterval(ctx, endpoint, in, setup, out, length, interval)` adds the USB/IP service interval for periodic interrupt transfers.
- `Session.IsochronousTransferDetailed(ctx, endpoint, in, out, length, startFrame, interval, packets)` sends isochronous requests and returns per-frame `IsoPacket` status.
- `Session.Close()` interrupts pending transfers and closes the socket. `ErrSessionClosed` identifies closure.

`DeviceBridge` provides the virtual-controller side of the transfer layer:

- `NewDeviceBridge(session, report)` validates that the descriptor plan belongs to the imported session.
- `Configured()` and `ConfigurationError()` report enumeration/configuration state.
- `Control` and `ControlDetailed` route endpoint-zero setup requests.
- `Transfer` and `TransferDetailed` route bulk or interrupt requests using endpoint addresses, including the direction bit.
- `TransferIsochronousDetailed(ctx, address, data, length, startFrame)` routes one isochronous service opportunity.
- `IsPersistentInterruptInput(address)` identifies HID-style interrupt-IN endpoints that can remain pending while idle.

The `in` direction is from the device to the caller. Use `go doc github.com/tarekwasfy01/MacUSBIP/pkg/usbip.Session` for the exact Go parameter types.

### USB audio helpers

- `FindAudioProfile(report, AudioInput|AudioOutput)` selects a supported USB Audio Class profile.
- `ConfigureAudioStream` configures one alternate setting.
- `ConfigureAudioStreams` configures full-duplex interfaces together.
- `NewAudioPacketizer(profile)` calculates 48 kHz packet payload sizes for each service interval.
- `SendAudioOutputPCM` configures and sends PCM to a device output.
- `StreamAudioOutputPCM` and `StreamAudioOutputPCMWithProgress` stream on an already configured output interface.
- `StreamAudioInputPCM` receives PCM into a UDP relay.
- `NewAudioUDPReader` reads packetized PCM from that local relay.
- `AudioPacketizer.NextPacketBytes()` returns the PCM payload size for the next service interval; `AudioUDPReader.Read()` implements `io.Reader` over incoming datagrams.

These are USB Audio Class transport helpers. They do not install or create virtual Core Audio devices. The app uses the HAL plugin for that local macOS audio integration.

### Status and speed helpers

- `ClassifyUSBStatus(status)` maps Linux USB/IP transfer status values to `USBStatusClass` constants.
- `DefaultControlPacketField(speed)` returns the `bMaxPacketSize0` descriptor value for a USB/IP speed.
- `SpeedUnknown`, `SpeedLow`, `SpeedFull`, `SpeedHigh`, `SpeedWireless`, `SpeedSuper`, and `SpeedSuperPlus` are USB/IP speed constants.
- `USBTransferError` retains the raw remote status for `errors.As` handling.
- `USBStatusSuccess`, `USBStatusTransaction`, `USBStatusStall`, `USBStatusTimeout`, `USBStatusOffline`, `USBStatusProtocol`, `USBStatusOverrun`, `USBStatusResources`, `USBStatusArgument`, `USBStatusCanceled`, and `USBStatusShortTransfer` enumerate the status classes.

`TransferCompletion` contains `Data`, `ActualLength`, and `IsoPackets`. Each `IsoPacket` reports its buffer `Offset`, requested `Length`, `ActualLength`, and USB/IP `Status`.

## Native macOS attach API

`pkg/macos` exports:

- `Probe() (ProbeResult, error)` checks the native controller capability without attaching a device.
- `StartImportedDevice(ctx, address, busID)` imports and enumerates one USB device through the virtual native controller.
- `StartImportedDevices(ctx, address, busIDs)` imports multiple devices on one controller.
- `Runtime.WaitForDeviceReady(ctx)`, `Runtime.Events()`, and `Runtime.Close()` manage enumeration, notifications, and detachment.

Build with cgo on macOS. Successful native use also requires Apple to grant the USB host-controller entitlement to the signing identity and the deployed executable to have the matching provisioning profile. The embedded PKG installs the signed MacUSBIP app and helper; an external command-line binary does not inherit those entitlements.

On non-macOS or cgo-disabled builds, this package keeps the same exported API shape and returns `macos.ErrUnsupported` for native operations. The protocol package `pkg/usbip` remains usable independently.

## Installer API

`pkg/installer` provides:

- `Verify() (Info, error)` checks the embedded ZIP structure and both release hashes.
- `Extract(destination) (path, error)` writes the exact PKG bytes to a temporary file under the chosen directory. The caller must remove the returned file.
- `Install(ctx) error` extracts to a temporary directory and runs `/usr/sbin/installer`; non-root macOS processes use Apple's administrator authorization prompt through `osascript`.
- `CheckAppleTrust(ctx, packagePath) error` runs `pkgutil --check-signature` and `xcrun stapler validate` on macOS.
- `Version` and `PackageSHA256` identify the bundled release artifact.

`Info` returns `Version`, `PackageName`, `PackageSHA256`, and `ArchiveSHA256`.

Example:

```go
package main

import (
	"context"
	"fmt"
	"log"

	"github.com/tarekwasfy01/MacUSBIP/pkg/installer"
)

func main() {
	info, err := installer.Verify()
	if err != nil {
		log.Fatal(err)
	}
	fmt.Printf("MacUSBIP %s, PKG sha256 %s\n", info.Version, info.PackageSHA256)
	if err := installer.Install(context.Background()); err != nil {
		log.Fatal(err)
	}
}
```

`Verify` proves byte integrity against the pinned release digest. `CheckAppleTrust` reports Apple's current signature and stapled-ticket validation. `Install` leaves signature checks to Apple's Installer and never requests or stores a password itself.

## Build constraints and licensing

The protocol client uses the Go standard library. The macOS host-controller bridge requires cgo, Xcode Command Line Tools, macOS 14 or newer, and Apple's restricted entitlement. See [Distribution](DISTRIBUTION.md) for signing and provisioning details. The project is BSD-2-Clause; see [third-party notices](../THIRD-PARTY-NOTICES.md) for preserved upstream licenses.
