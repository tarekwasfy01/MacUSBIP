# MacUSBIP

[![PyPI version](https://img.shields.io/pypi/v/macusbip.svg)](https://pypi.org/project/macusbip/)
<a href="https://pkg.go.dev/github.com/tarekwasfy01/MacUSBIP"><img src="https://pkg.go.dev/badge/github.com/tarekwasfy01/MacUSBIP.svg" alt="Go Reference"></a>

**USB/IP client and sharing server for macOS.** Share a USB device from one Mac and attach it on another. MacUSBIP provides a SwiftUI app and a diagnostic CLI backed by the same Go transport engine.

The tested Mac-to-Mac paths include USB mass storage mounted in Finder and USB audio through a temporary Core Audio HAL plugin. Hardware support is device-specific. See the [hardware test record](docs/TESTED-HARDWARE.md) for the exact configurations and limitations.

## Compatibility

| Connection | HID | Audio | Mass Storage |
|---|:---:|:---:|:---:|
| Mac → Mac | 🟢 | 🟢 | 🟢 |
| Mac → Linux | 🟢 | 🟢 | 🟢 |
| Linux → Mac | 🟢 | 🟢 | 🟢 |
| Mac → Windows | 🟢 | 🟢 | 🟢 |
| Windows → Mac | 🟢 | 🟢 | 🟢 |

🟢 means at least one successful test for the listed device class. Results are device-specific. Audio includes USB transport tests, and the Mac → Windows storage result covers USB enumeration. Some Windows tests used a relay or a direct USB/IP probe. See the [detailed test notes](docs/COMPATIBILITY-TESTS.md) for devices, tools and limitations.

[Compatibility details](docs/COMPATIBILITY-MATRIX.md)

## Features

| Feature | Behavior |
| --- | --- |
| Discovery | Find USB/IP servers on the local network or enter a host and port. |
| Sharing | Select local USB devices and start or stop the privileged sharing server. Only selected devices are exported. |
| USB attach | Enumerate and attach supported remote devices through Apple's USB host-controller interface. Detach from the app or CLI. |
| Mass storage | USB BOT/SCSI devices can appear as macOS disks and mount in Finder. Udisk 2.0 passed a cross-Mac Finder mount and file write, copy, rename, readback and hash checks. |
| Audio | A temporary Core Audio HAL plugin exposes virtual audio endpoints. The tested MOTU M4 supports four input and four output channels at 48 kHz through the Mac-to-Mac USB/IP audio path. |
| Diagnostics | Inspect descriptors, view detailed transfer logs, export diagnostics and use the CLI for repeatable tests. |

Mass storage remains experimental across untested drives and filesystems. A USB bridge being active does not by itself prove a filesystem mounted. Audio is tested on the MOTU M4 configuration above, not every USB audio interface.

## Install

The Homebrew Cask is maintained in this repository at `Casks/macusbip.rb`. Add the main MacUSBIP repository as a custom tap and trust it in Homebrew:

```sh
brew tap tarekwasfy01/macusbip https://github.com/tarekwasfy01/MacUSBIP.git
brew trust https://github.com/tarekwasfy01/MacUSBIP.git
brew install --cask macusbip
```

The cask installs the Developer ID signed and notarized PKG, which includes the privileged sharing helper. macOS requests administrator approval during installation. Upgrade with `brew upgrade --cask macusbip` and remove it with `brew uninstall --cask macusbip`.

### Install from PyPI

The [`macusbip` package on PyPI](https://pypi.org/project/macusbip/) bundles the signed MacUSBIP installer. Install the Python wrapper, then run its command to launch Apple's installer:

```sh
python3 -m pip install macusbip
macusbip
```

The installer asks macOS for administrator approval. Check the embedded package before launching it with `macusbip verify`. Pip installs the wrapper only; it does not run privileged installers automatically. This method requires Python 3.9 or newer.

### Install directly from a GitHub release

The [GitHub Releases page](https://github.com/tarekwasfy01/MacUSBIP/releases) provides the signed PKG and app ZIP for direct download. Download the PKG and open it to install the app and privileged sharing helper. The app ZIP is useful for inspection and testing, while the PKG is recommended for normal installation.

The [Python package README](python-package/README.md) documents the installer command and the complete MacUSBIP app CLI.

### Go SDK

The [`go-package` branch](https://github.com/tarekwasfy01/MacUSBIP/tree/go-package) provides Go packages for the USB/IP client and transfer APIs, the macOS attach bridge, and the signed PKG installer. Go 1.21 or newer is required. Native macOS attachment requires cgo and Apple's authorized USB host-controller entitlement; using the SDK does not grant that entitlement to another app.

Install the package you need from the branch:

```sh
go get github.com/tarekwasfy01/MacUSBIP/pkg/usbip@go-package
go get github.com/tarekwasfy01/MacUSBIP/pkg/macos@go-package
go get github.com/tarekwasfy01/MacUSBIP/pkg/installer@go-package
```

The installer package verifies and extracts the embedded notarized PKG and can invoke Apple's installer with macOS administrator authorization. See the [Go SDK guide](https://github.com/tarekwasfy01/MacUSBIP/blob/go-package/docs/GO-PACKAGE.md) for API examples and details. The USB/IP export server remains implemented in Swift.

- macOS 14 or newer, on Apple silicon or Intel.
- Administrator authorization is required to install or start the sharing helper and to install or remove the temporary audio HAL plugin.
- Use a trusted LAN or an appropriately secured tunnel. USB/IP does not authenticate peers or encrypt traffic.

## Share a device

1. Install the PKG on the host Mac. Open MacUSBIP and select **Share**.
2. Connect the USB device and enable its share switch. Start the server and approve the macOS administrator prompt.
3. On the receiving Mac, open **Connect**, find the host or enter `host:3240`, then refresh.
4. Select the device and choose **Attach selected**. For storage, check Finder or Disk Utility for the mounted volume. For USB audio, select **System audio** instead.
5. Eject a mounted disk in Finder before detaching it. Stop system audio or detach the USB bridge when finished. Stop the host server when it is no longer needed.

The host may release its local driver while a device is exported. Do not mount or write the same storage device on both Macs. Do not detach storage during writes.

## Audio transport

On the receiving Mac, **System audio** installs the bundled HAL plugin with administrator approval. Core Audio exposes MacUSBIP virtual speakers and a virtual microphone. Playback travels from Core Audio through the local PCM relay and USB/IP isochronous OUT to the remote device. Capture travels in the opposite direction through isochronous IN. The app restores the previous output and removes its temporary plugin when the stream stops.

Installing or removing the HAL plugin restarts Core Audio and may interrupt other audio applications. See [Audio transport](docs/AUDIO-TRANSPORT.md) for lifecycle and troubleshooting.

## CLI

The installed executable is `/Applications/USBIP Client.app/Contents/MacOS/USBIPMac`. Use `--usbip-cli help` for the command list. The [complete CLI reference](docs/CLI.md) covers discovery, sharing, attach, audio, configuration, logs and remote control.

```sh
USBIP="/Applications/USBIP Client.app/Contents/MacOS/USBIPMac"
"$USBIP" --usbip-cli discover
"$USBIP" --usbip-cli list 192.168.1.20:3240
"$USBIP" --usbip-cli attach 192.168.1.20:3240 20-2 --debug
```

The attach command stays running until Ctrl+C. Use the GUI or CLI for a session, and avoid attaching the same device twice.

## Build and test

Install Xcode command line tools and Go 1.25 or newer. The build scripts use `GO` when supplied and otherwise look for Go on PATH.

```sh
./scripts/build.sh
./scripts/build-universal.sh
go test ./...
python3 -m unittest discover -s tools -p 'test_*.py'
MACUSBIP_SIMULATOR_TEST=1 go test ./internal/usbipclient -run TestRAMDiskWireRoundTrip -count=1
```

Unsigned builds are for development. Native USB attachment requires Apple's authorized USB host-controller entitlement and matching provisioning profile. Public distribution also requires Developer ID signing and notarization. See [Distribution](docs/DISTRIBUTION.md) for the release process. The loopback RAM simulator never accesses physical disks.

## Documentation

- [CLI reference](docs/CLI.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Audio transport and HAL lifecycle](docs/AUDIO-TRANSPORT.md)
- [Compatibility matrix](docs/COMPATIBILITY-MATRIX.md)
- [Cross-platform test notes](docs/COMPATIBILITY-TESTS.md)
- [Hardware test record](docs/TESTED-HARDWARE.md)
- [Security and reporting](docs/SECURITY.md)
- [Distribution and signing](docs/DISTRIBUTION.md)
- [Changelog](CHANGELOG.md)
- [Third-party notices](THIRD-PARTY-NOTICES.md)

## License

Original MacUSBIP source is BSD-2-Clause. Vendored components retain their respective licenses. See [LICENSE](LICENSE) and [third-party notices](THIRD-PARTY-NOTICES.md).
