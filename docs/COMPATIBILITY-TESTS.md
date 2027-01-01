# Cross-platform USB/IP compatibility tests

## Ubuntu Linux USB/IP ↔ MacUSBIP

Tested with MacUSBIP 0.1.58 (build 58), Ubuntu 26.04, Linux 7.0.0-27-generic, and Ubuntu's usbip/usbipd 2.0 with the kernel usbip_host and vhci_hcd drivers. Ubuntu ran in QEMU. The Linux-exported devices were emulated USB devices, not physical hardware.

| Direction | Device class | Result | Evidence |
| --- | --- | --- | --- |
| Linux usbipd → MacUSBIP | HID | Transport passed | QEMU USB mouse enumerated on macOS. A generated relative movement produced the HID interrupt report `00 0c 00 00` through the MacUSBIP Go transport. Native macOS application input was not independently verified. |
| Linux usbipd → MacUSBIP | Audio output | Stream passed | QEMU USB Audio, UAC1, stereo 48 kHz. A generated tone produced nonzero HAL PCM samples and the client submitted isochronous OUT packets. Physical playback was not verified. |
| Linux usbipd → MacUSBIP | Audio input | Not tested | The QEMU audio device exposed output only. |
| Linux usbipd → MacUSBIP | Mass storage | BOT transport passed | A disposable 32 MiB QEMU disk passed capacity detection, 512-byte write/read, restoration and readback through MacUSBIP's Go device bridge. macOS enumerated the USB device, but a mounted filesystem was not verified. A SuperSpeed device was rejected by the client's speed plan. |
| MacUSBIP server → Linux usbip/VHCI | HID | Partial / failed input | Linux listed and imported the physical USB mouse. The kernel reported `input irq status -22`; working input was not verified. |
| MacUSBIP server → Linux usbip/VHCI | Audio | Failed enumeration | MOTU M4 was listed and the import was initiated. Linux reported descriptor read errors `-71` and no ALSA sound card appeared. No playback or capture was verified. |
| MacUSBIP server → Linux usbip/VHCI | Mass storage | Not tested | No dedicated empty physical USB test disk was available. An existing physical disk was not shared because its contents were unknown. |

## MacUSBIP → WSL2 on the Windows laptop

WSL kernel `6.18.33.2-microsoft-standard-WSL2`, Ubuntu `usbip` binary from `linux-tools-7.0.0-14-generic`, invoked directly. The Mac server answered `usbip list` over WSL's existing NAT network.

| Device | Result | Evidence |
| --- | --- | --- |
| SINOWEALTH mouse `258a:1007` | Failed | VHCI accepted the attach, but Linux descriptor reads returned `-71`. The matching server log reports `IOUSBHostInterface init` failure (`-536870199`). |
| Logitech USB Optical Mouse `046d:c077` | Passed | WSL bound `hid-generic`. After physical input on the mouse connected to the Mac, `/dev/hidraw0` returned `00 00 00 01`. Port 0 detached successfully afterward. |
| MOTU M4 `07fd:0008` | Failed | VHCI accepted the attach, but descriptor reads returned `-71` and WSL could not enumerate the device. Playback and capture were blocked. The Mac server log reports `IOUSBHostInterface init` failure (`-536870199`). Restarting the MacUSBIP server reproduced both errors. |
| Udisk 2.0 `1221:3234` | Failed | Linux detected a 2.10 GB mass storage device as `/dev/sde`. The server logged a failed bulk-IN transfer with 3584 of 4096 bytes, and the read-only `dd` attempt ended with `No such device or address`. |

## Local Mac → Mac control test

The Udisk 2.0 `1221:3234` completed a 4096-byte SCSI `READ(10)` from LBA 128 through the MacUSBIP server over loopback, with a successful SCSI completion status. Later attempts at the same LBA timed out. The WSL2 block-read result above is separate. The MOTU M4 also reproduced `-71` on the Mac over loopback, with the same IOKit interface-open error in the server log.

## MacUSBIP → native Windows

The native Windows 11 laptop was tested with `usbip-win2` 0.9.7.8 and then 0.9.8.1. With 0.9.7.8, Logitech HID, HyperX audio and Udisk storage attach attempts returned Windows error 122. The official 0.9.8.1 installer was verified with Authenticode and installed for the retest.

With 0.9.8.1 the SINOWEALTH mouse attached briefly, but the Mac server closed the connection on the first submit. A local diagnostic relay recorded `number_of_packets = 0xffffffff` on the first control transfer. usbip-win2 defines this as its non-isochronous sentinel. The Mac server's stream framer rejects it as an oversized unsigned count.

A second test normalized only that sentinel to zero in the temporary relay. The connection progressed to repeated control-transfer responses with status `-71`, and the mouse did not appear as a working Windows mouse despite physical movement and clicking. No HID pass was established. The test import and relays were stopped. Audio and storage were not re-tested on 0.9.8.1 after the shared framing failure was identified. The MacUSBIP source was unchanged.

### Native Windows retest with external relay

With usbip-win2 0.9.8.1 and a separate relay translating the non-ISO sentinel,
Logitech 046d:c077 appeared in Windows PnP as a mouse and USB HID device with
status OK and problem code 0. The user then moved and clicked the mouse during a repeat test. The relay
observed 139 nonzero 4-byte interrupt-IN reports. Windows application-level
cursor events were not independently verified. HyperX and MOTU did not appear as Windows audio devices. The server
reported IOUSBHostInterface init error -536870199 (kIOReturnInternalError).
The Udisk import did not produce a Windows USB disk; the server also reported
that the matching USB service could not be found. No audio stream or storage
read/write pass was established. These results use the relay and do not imply
direct compatibility. The standalone relay is in the sibling directory
MacUSBIP-Win2-Relay. MacUSBIP source was unchanged.

### Alternative Windows client: cezanne/usbip-win

Tested usbip-win 0.3.6-dev (UDE, Microsoft-signed VHCI driver) on Windows 11.
A TCP relay exposed the loopback-only MacUSBIP server to the laptop without
changing USB/IP packets. No non-ISO normalization was used.

Logitech 046d:c077 attached to port 0 and appeared as a healthy Windows HID
mouse (PnP status OK). The user moved and clicked it during the connection.
The Udisk 1221:3234 attached and appeared as a USB mass-storage device (pass
for USB enumeration, as requested). The read-only disk probe stalled before
a verified read. HyperX and MOTU
attach attempts failed. The relay was stopped. MacUSBIP source was unchanged.

### HyperX Windows retest after server restart

Restarting the MacUSBIP server cleared the initial IOUSBHostInterface error.
With usbip-win2 through the non-ISO normalization relay, Windows enumerated
HyperX Virtual Surround Sound as MEDIA with status OK. The RDP session exposed
only Remoteaudio, so native HyperX playback could not be selected there.

A separate Windows Go USB/IP probe then configured HyperX output and completed
100 isochronous OUT packets, totaling 19,200 PCM bytes. This establishes USB
output transport. Physical playback and capture were not verified. MacUSBIP
source was unchanged.

## Windows → Mac

Tested with `usbipd-win` 5.3.0 on Windows and the installed MacUSBIP client. The user connected a Logitech USB Optical Mouse, HyperX Virtual Surround Sound headset and Udisk 2.0 as test devices.

| Device | Result | Evidence |
| --- | --- | --- |
| Logitech `046d:c077` | USB transport passed | macOS enumerated the mouse and received successful 4-byte interrupt transfers. The user moved and clicked it during the test. Native input events were not independently recorded. |
| Udisk `1221:3234` | Passed | macOS mounted the volume. A 64 KiB temporary file was written, flushed, read back and verified by SHA-256, then removed. |
| HyperX `0951:16a4` | USB output passed | Two short direct USB/IP output runs each completed 500 isochronous packets and 96,000 bytes of generated PCM. A longer run stopped after 550 packets with status `-32`. The HAL route failed with UDP `connection refused` on port 38760. A separate input probe received 524,544 bytes including 7,174 nonzero 16-bit samples before an IN packet returned `-32`. The user confirmed no physical headphones or microphone were connected. The pass covers acknowledged USB output only. |

The direct audio probe used a temporary copy of the Go USB/IP library and a loopback TCP relay. It bypassed the HAL audio bridge. The MacUSBIP source was unchanged.

## Interpretation

Linux USB/IP management requests worked in both directions. The functional results differ by direction and device class. The Linux-to-Mac results above establish the tested transport paths with the stated virtual devices, not universal hardware compatibility. Native macOS filesystem mounting, audio capture, Linux input events and physical audio output remain to be verified.

The MacUSBIP Swift server currently bounds the USB/IP packet count as an unsigned value. Check compatibility with Linux non-isochronous request conventions when investigating the Linux import errors. The test did not establish the root cause of every failure.

## Test procedure

1. On Ubuntu, load `usbip_host` and `vhci_hcd`, then run `usbipd` and bind only the dedicated test devices with `usbip bind -b BUSID`.
2. On macOS, use `--usbip-cli list HOST:3240` and `inspect HOST:3240 BUSID`. For audio use `audio-start`; stop with Ctrl+C to restore the previous output.
3. For the reverse direction, start the MacUSBIP server and use `usbip list -r HOST` and `sudo usbip attach -r HOST -b BUSID` on Ubuntu. Check `usbip port`, kernel messages and class drivers, then detach the imported port.
4. For storage, use an explicitly designated disposable disk. Check a read/write/readback cycle and restore the original test data. Never share a disk containing unknown or private data.
5. For HID, verify a generated input report or actual input event. For audio, verify nonzero samples separately for playback and capture.

## Project references

- [Linux USB/IP protocol documentation](https://docs.kernel.org/usb/usbip_protocol.html)
- [Linux kernel USB/IP tools and drivers](https://github.com/torvalds/linux/tree/master/tools/usb/usbip)
- [usbip-win2](https://github.com/vadimgrn/usbip-win2) is a Windows client. It was not tested in this Ubuntu run. Do not list it as verified compatible on the basis of these results.
