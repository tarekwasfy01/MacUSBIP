# Architecture

MacUSBIP has three main paths:

1. **SwiftUI app:** server discovery, device lists, sharing controls, attach/detach controls, and activity diagnostics.
2. **Go client engine:** USB/IP control and transfer protocol, descriptor parsing, attachment planning, and the bridge between USB/IP transfers and macOS host-controller queues.
3. **macOS native bridge:** Objective-C/Objective-C++ and Go/cgo code around `IOUSBHostControllerInterface`, USB device profiles, endpoint queues, DMA-safe transfer buffers, and native completion handling.

The GUI and diagnostic CLI call the same exported Go API. Attach is not a file-copy operation: the receiving Mac enumerates a virtual USB device and asks its normal system drivers to bind to it.

The optional sharing service is a separate `SMAppService` LaunchDaemon embedded in the app. It uses `IOUSBHostDevice.deviceCapture` to take a selected local device while it is shared, then serves USB/IP over TCP. The first activation requires administrator approval in System Settings. The service runs with root privileges and the USB/IP protocol is unauthenticated; keep it on a trusted network and stop sharing when finished.

## Build layout

- `App/USBIPMacApp.swift` — app UI and diagnostic CLI entry point.
- `cmd/usbip-app/` — exported Go API used by Swift.
- `internal/usbipclient/` — USB/IP protocol and client session.
- `internal/machost/` — macOS virtual host controller and native USB queue integration.
- `Server/usbipd-peer/` — embedded Swift USB/IP server core.
- `scripts/build.sh` — single-architecture build.
- `scripts/build-universal.sh` — arm64 + x86_64 build.
- `scripts/build-installer.sh` — Developer ID Installer package creation.

The HCI entitlement file is a declaration only; entitlement use is authorized by Apple's provisioning profile at code-signing/runtime validation.
