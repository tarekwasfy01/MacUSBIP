# Cross-platform device tests

This record summarizes successful USB/IP checks by direction. A successful
check applies to the device and transport path described. USB enumeration,
USB data transfer, filesystem operations and physical audio playback are
separate levels of verification.

See the [compatibility matrix](COMPATIBILITY-MATRIX.md) for the overview and
the [hardware test record](TESTED-HARDWARE.md) for physical Mac-to-Mac tests.

## Mac → Mac

| Class | Device | Verified result |
| --- | --- | --- |
| HID | Logitech USB Optical Mouse, `046d:c077` | USB descriptors completed and the receiving Mac enumerated an IOHIDDevice. |
| Audio | MOTU M4, `07fd:0008` | The HAL audio path selected 48 kHz, four input and four output channels. Isochronous IN and OUT transfers completed and a 440 Hz tone reached the relay. |
| Audio | HyperX Virtual Surround Sound, `0951:16a4` | A local USB/IP output probe completed 100 isochronous packets. |
| Mass storage | Udisk 2.0, `1221:3234` | The receiving Mac mounted the exFAT volume. File write, readback, copy and SHA-256 checks passed. |

## Mac → Linux

Tested with Ubuntu USB/IP tools and WSL2 on the Windows laptop. The Linux
client uses the kernel `vhci_hcd` driver.

| Class | Device | Verified result |
| --- | --- | --- |
| HID | Logitech USB Optical Mouse, `046d:c077` | WSL bound `hid-generic`. Physical movement produced a four-byte report on `/dev/hidraw0`. |
| Audio | HyperX Virtual Surround Sound, `0951:16a4` | WSL2 registered the device with ALSA for playback and capture. This check covers audio-device registration. |
| Mass storage | Udisk 2.0, `1221:3234` | USB storage was recognized in Linux. The successful storage result was reported by the project maintainer. |

## Linux → Mac

Ubuntu ran in QEMU with emulated USB devices and the Linux `usbipd` server.
The test used MacUSBIP 0.1.58 and Ubuntu's USB/IP tools.

| Class | Device | Verified result |
| --- | --- | --- |
| HID | QEMU USB mouse | macOS enumerated the mouse. A generated movement produced a HID interrupt report through the MacUSBIP transport. |
| Audio | QEMU USB Audio, UAC1, stereo 48 kHz | A generated tone produced nonzero HAL PCM samples and the client submitted isochronous OUT packets. |
| Mass storage | QEMU 32 MiB disk | The Go device bridge detected capacity and completed a 512-byte write, readback and restoration. macOS enumerated the USB device. |

## Mac → Windows

Windows 11 was tested with [usbip-win](https://github.com/cezanne/usbip-win)
and [usbip-win2](https://github.com/vadimgrn/usbip-win2). A separate relay
was used for the Windows connections. The usbip-win2 path used a non-ISO
packet-count adapter. A direct USB/IP probe running on Windows was used for
the audio transfer measurement.

| Class | Device | Verified result |
| --- | --- | --- |
| HID | Logitech USB Optical Mouse, `046d:c077` | Windows recognized the HID mouse with status OK. Movement and clicking produced nonzero interrupt-IN reports on the usbip-win2 relay. |
| Audio | HyperX Virtual Surround Sound, `0951:16a4` | Windows recognized the audio device with status OK after restarting the Mac server. The direct probe completed 100 isochronous OUT packets, totaling 19,200 PCM bytes. |
| Mass storage | Udisk 2.0, `1221:3234` | usbip-win recognized the device as USB mass storage. The matrix counts USB enumeration for this result. |

## Windows → Mac

Tested with [usbipd-win](https://github.com/dorssel/usbipd-win) 5.3.0 and
the MacUSBIP client.

| Class | Device | Verified result |
| --- | --- | --- |
| HID | Logitech USB Optical Mouse, `046d:c077` | macOS enumerated the mouse and received successful four-byte interrupt transfers. The user moved and clicked the mouse. |
| Audio | HyperX Virtual Surround Sound, `0951:16a4` | Two direct USB/IP output runs each completed 500 isochronous packets and 96,000 PCM bytes. A separate input probe received 524,544 bytes, including nonzero samples. |
| Mass storage | Udisk 2.0, `1221:3234` | macOS mounted the volume. A 64 KiB temporary file was written, flushed, read back and verified by SHA-256, then removed. |

The audio probes measure USB transfers. Physical headphone or microphone
operation was not part of the HyperX test.

## Test tools

- [Linux USB/IP protocol documentation](https://docs.kernel.org/usb/usbip_protocol.html)
- [Linux kernel USB/IP tools](https://github.com/torvalds/linux/tree/master/tools/usb/usbip)
- [usbip-win](https://github.com/cezanne/usbip-win)
- [usbip-win2](https://github.com/vadimgrn/usbip-win2)
- [usbipd-win](https://github.com/dorssel/usbipd-win)

Use dedicated test media for storage checks. USB/IP traffic should stay on a
trusted network or use a separately secured connection.
