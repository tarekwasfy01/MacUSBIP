# MacUSBIP — USB/IP for macOS

**Mac-to-Mac USB/IP with working USB audio transport through a Core Audio HAL plugin.** MacUSBIP shares USB devices from one Mac and attaches them on another. The tested audio path uses a temporary virtual Core Audio device to bridge PCM to and from USB/IP isochronous transfers. A MOTU M4 has been tested with four input and four output channels at 48 kHz.

> Many macOS USB/IP clients document USB audio and other isochronous devices as unsupported; for example, [usbip-macos lists isochronous devices as a limitation](https://github.com/karstx/usbip-macos#limitations). MacUSBIP adds an end-to-end HAL audio bridge for the tested MOTU M4 path. The HAL plugin exposes virtual speakers and a virtual microphone on the receiving Mac; USB/IP carries audio in both directions to the remote USB audio device.

## Download

The current notarized universal release is [MacUSBIP 0.1.49](https://github.com/tarekwasfy01/MacUSBIP/releases/tag/v0.1.49).

- [Notarized installer package](https://github.com/tarekwasfy01/MacUSBIP/releases/download/v0.1.49/MacUSBIP-0.1.49.pkg)
- [Notarized universal app ZIP](https://github.com/tarekwasfy01/MacUSBIP/releases/download/v0.1.49/MacUSBIP-0.1.49-app.zip)
- [SHA-256 checksums](https://github.com/tarekwasfy01/MacUSBIP/releases/download/v0.1.49/MacUSBIP-0.1.49.sha256)

The app and installer are Developer ID signed, Apple-notarized, and stapled. The universal build supports Apple silicon and Intel Macs.

## What works

- Discover USB/IP servers on the local network or enter a server address.
- List, share, attach, and detach USB devices using the app and its diagnostic CLI.
- Attach HID devices through Apple's USB host controller interface.
- Carry USB Audio Class audio between Macs through USB/IP isochronous transfers and the MacUSBIP Core Audio HAL plugin.
- Route macOS system output to the remote device and route the remote device's USB audio input to a virtual microphone.
- Expose four input and four output channels for devices such as the MOTU M4 at 48 kHz.

The GUI and CLI use the same Go attach and audio transport paths.

## Audio transport

On the receiving Mac, starting **System audio** installs the bundled MacUSBIP Audio HAL plugin with administrator authorization. Core Audio then sees virtual speakers and a virtual microphone. MacUSBIP routes system output through the HAL plugin to USB/IP isochronous OUT and routes USB/IP isochronous IN back to the virtual microphone.

The HAL plugin opens its local audio bridge as soon as Core Audio loads it, so USB input can start before an application opens the virtual microphone. When audio stops or the device detaches, MacUSBIP restores the previous audio output and removes its temporary HAL installation. The physical USB audio device is held exclusively by the USB/IP session while streaming.

**Tested device:** MOTU M4, 48 kHz, four input and four output channels. A live test confirmed a sustained attach, continuous isochronous transfers, and a short test tone reaching the USB/IP audio relay. See [Audio transport and test notes](docs/AUDIO-TRANSPORT.md) and [tested hardware](docs/TESTED-HARDWARE.md).

## Other device classes

HID attachment has been tested with a Logitech USB Optical Mouse. USB mass storage is currently unsupported: flash-drive enumeration did not complete in testing. Other device classes and audio interfaces have not all been tested; compatibility depends on descriptors, endpoint types, and macOS device support.

## Requirements

- macOS 14 or newer.
- A USB/IP peer reachable on a trusted LAN or secured network tunnel. USB/IP does not provide encryption or peer authentication.
- Apple-authorized USB host-controller-interface provisioning for client attach. The signed release embeds the authorized Developer ID profile; no profile or signing credential is included in source.
- Administrator authorization for the optional root sharing daemon and for installing/removing the temporary audio HAL plugin.

## Install and use

1. Download and open the notarized PKG, or unzip the standalone app.
2. On the host Mac, start the USB/IP server and share the desired device.
3. On the receiving Mac, discover the host or enter its address and refresh the device list.
4. Attach a supported HID device. For audio devices, use **System audio** to install and start the HAL-backed audio route.
5. Detach or stop system audio when finished.

Sharing gives the remote Mac exclusive ownership for the duration of the session. The host may release its local driver while the device is shared.

## Build from source

Install Xcode command line tools and Go 1.27.4 or newer. Then build a single-architecture app:

    ./scripts/build.sh

Build a universal app for arm64 and x86_64:

    ./scripts/build-universal.sh

The app is emitted under build. A local HAL driver can be built with:

    ./Audio/build-hal.sh

Actual USB attachment requires Apple's authorized HCI entitlement and provisioning profile. Local release signing also needs Developer ID credentials and notarization access. Never commit signing identities, private keys, API keys, or provisioning profiles.

## Documentation

- [Audio transport and HAL lifecycle](docs/AUDIO-TRANSPORT.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Hardware test record](docs/TESTED-HARDWARE.md)
- [Security notes](docs/SECURITY.md)
- [Distribution and signing](docs/DISTRIBUTION.md)
- [Release notes](CHANGELOG.md)
- [Third-party notices](THIRD-PARTY-NOTICES.md)

## License

MacUSBIP's original application and Go engine are BSD-2-Clause. Vendored components retain their own licenses; see [LICENSE](LICENSE) and [third-party notices](THIRD-PARTY-NOTICES.md).
