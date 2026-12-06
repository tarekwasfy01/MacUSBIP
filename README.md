# MacUSBIP — USB/IP client for macOS

## Download
https://github.com/tarekwasfy01/MacUSBIP/releases/download/v0.1.32-alpha.1/MacUSBIP-0.1.32.pkg

## Info

MacUSBIP is a native macOS app for discovering USB/IP servers on a local network and attaching remote USB devices to the Mac through Apple's `IOUSBHostControllerInterface`.

> **Alpha status:** HID attachment (tested with a Logitech USB Optical Mouse) has been demonstrated on two Macs. A Developer ID provisioning profile containing Apple's USB host-controller entitlement is now embedded in the signed universal build. That build has not yet been notarized or tested on a clean Mac, so the binary release remains a draft. Audio/isochronous devices and USB mass storage are out of scope and unverified.

## Features

- Discover and list USB/IP servers and exported devices.
- Attach and detach a remote device through the macOS USB host stack.
- Share locally attached devices through a privileged USB/IP server.
- Native SwiftUI interface and command line diagnostics using the same client/server code paths.
- Universal `arm64` and `x86_64` build.

## Requirements

- macOS 14 or newer.
- A USB/IP server on a trusted network (USB/IP itself does not encrypt or authenticate traffic).
- For device attachment, an Apple-authorized Developer ID provisioning profile containing `com.apple.developer.usb.host-controller-interface`. The signed app embeds this distribution profile. Never publish the separate Development profile used for registered-device testing.
- Administrator approval for the optional local sharing daemon. The daemon captures selected devices and runs the USB/IP listener as root.

## Build from source

Install Xcode command line tools and Go 1.25 or newer, then run:

```sh
./scripts/build.sh
```

The app is emitted at `build/USBIP Client.app`. To create a universal build:

```sh
./scripts/build-universal.sh
```

An unsigned build can list devices and exercise the protocol. Actual macOS attach requires an authorized HCI entitlement. Do not add a provisioning profile or signing key to the repository.

## Use

1. Launch the app.
2. Enter a USB/IP server as `host:3240`, or discover it on the local network.
3. Refresh the device list and choose a supported HID device.
4. Attach the device. Detach it from the app when finished.

The sender's operating system temporarily releases the shared device while a client owns it. Avoid sharing devices that are in active use.

## Alpha scope

The alpha's only hardware-backed compatibility claim is USB HID. The tested path enumerated a Logitech USB Optical Mouse as both an `IOUSBHostDevice` and an `IOHIDDevice` on the receiving Mac. This proves attachment/enumeration; it is not a broad compatibility claim for every HID device or a guarantee that every input report works.

Audio and other isochronous devices are not supported. USB mass storage is not supported: the current read-only flash-drive test did not complete enumeration. Other device classes are experimental and should be treated as unsupported until documented hardware tests pass.

## Distribution signing status

The signed Developer ID build embeds a matching profile with `ProvisionsAllDevices` and the HCI entitlement. The app and installer have trusted Apple timestamps. Notarization and a clean-machine HID attach test are still pending, so do not treat the current draft binary as a finished public release.

See [Alpha scope](docs/ALPHA.md), [architecture](docs/ARCHITECTURE.md), [security notes](docs/SECURITY.md), [hardware test record](docs/TESTED-HARDWARE.md), and [third-party notices](THIRD-PARTY-NOTICES.md).

## Licensing

The original MacUSBIP application and Go engine are BSD-2-Clause. `Server/usbipd-peer` is MIT-licensed. Adapted USB/IP protocol and status code retain their upstream MIT/BSD-2-Clause notices. Go runtime notices are included. See [LICENSE](LICENSE) and [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
