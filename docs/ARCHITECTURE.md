# Architecture

MacUSBIP combines the USB/IP protocol with macOS native USB and Core Audio APIs.

1. **SwiftUI app:** discovery, device lists, sharing controls, attach/detach actions, system-audio controls, and diagnostics.
2. **Go client engine:** USB/IP control and transfer protocol, descriptor parsing, USB Audio Class profile selection, isochronous PCM conversion, and the shared GUI/CLI attach path.
3. **macOS USB bridge:** Objective-C/Objective-C++ and Go/cgo integration with IOUSBHostControllerInterface, USB profiles, endpoint queues, DMA-safe transfer buffers, and native completion handling.
4. **Core Audio HAL plugin:** a temporary virtual input/output device installed on the receiving Mac. Its realtime callbacks exchange PCM with the Go audio transport over loopback UDP.
5. **USB/IP sharing daemon:** an app-managed privileged service that captures selected local USB devices and exports them over TCP.

## Audio data flow

Playback flows from Core Audio through the HAL output callback to the Go client, then through USB/IP isochronous OUT to the remote device. Capture flows from the device through USB/IP isochronous IN, into the Go relay and HAL input callback, then to Core Audio applications.

The UDP bridge is local to one Mac and is not the inter-Mac transport. USB/IP carries device transfers between Macs. The HAL input socket binds as soon as Core Audio loads the plugin so an early USB input transfer cannot fail before an application opens the virtual microphone.

## Build layout

- App/USBIPMacApp.swift — GUI, CLI entry point, audio lifecycle, and privilege prompts.
- cmd/usbip-app/ — exported Go API called from Swift.
- internal/usbipclient/ — USB/IP client, audio profile/stream handling, and protocol tests.
- internal/machost/ — macOS virtual host controller and native USB queue integration.
- Audio/HAL/ — Core Audio HAL plugin.
- ThirdParty/libASPL/ — vendored HAL framework with preserved notices.
- Server/usbipd-peer/ — embedded Swift USB/IP server core.
- scripts/build.sh — single-architecture build.
- scripts/build-universal.sh — universal arm64 and x86_64 build.
- scripts/build-installer.sh — signed or local PKG creation.

## Privileges and trust

The optional USB/IP server runs with root privileges to capture local USB devices and listen for clients. Audio setup installs a system HAL plugin with administrator authorization and restarts Core Audio. USB/IP has no built-in encryption or peer authentication; use a trusted network.
