# Tested hardware

The following records describe successful physical-device tests. For Linux,
Windows and emulated devices, see the [cross-platform test notes](COMPATIBILITY-TESTS.md).

## Logitech USB Optical Mouse

- USB ID `046d:c077`
- The receiving Mac enumerated the USB device and its matching IOHIDDevice.
- WSL2 bound `hid-generic` and received a four-byte report after physical movement.
- Windows recognized the mouse through usbip-win and usbip-win2. The latter
  path recorded nonzero interrupt-IN reports during movement and clicking.
- Windows → Mac completed USB interrupt transfers.

## MOTU M4

- USB ID `07fd:0008`, USB Audio Class 2
- Mac → Mac selected the 48 kHz profile with four input and four output channels.
- Isochronous IN and OUT transfers completed, and a 440 Hz tone reached the
  HAL-to-USB/IP relay.

## HyperX Virtual Surround Sound

- USB ID `0951:16a4`
- Mac → Linux registered the device with ALSA for playback and capture.
- Mac → Windows registered the HyperX audio device. A direct Windows USB/IP
  probe completed 100 output packets carrying 19,200 PCM bytes.
- Windows → Mac completed two 500-packet output runs. A separate input probe
  received 524,544 bytes, including nonzero samples.
- These HyperX stream checks cover USB data transport.

## Udisk 2.0

- USB ID `1221:3234`, USB mass storage using Bulk-Only Transport and SCSI.
- Mac → Mac mounted the exFAT volume in Finder. A 16 KiB file and a 1 MiB
  random file were written, synced, read back and SHA-256 checked. A GUI
  attachment also completed two 64 KiB write/copy/readback checks.
- Mac → Linux recognized the USB storage device, with a successful result
  reported by the project maintainer.
- Mac → Windows enumerated the device as USB mass storage using usbip-win.
- Windows → Mac mounted the volume and passed a 64 KiB write/readback and
  SHA-256 check.

## Synthetic storage test

The loopback RAM simulator in `tools/usbip-scsi-ramdisk.py` provided a
16 MiB BOT disk. The MacUSBIP client enumerated and mounted it as FAT16.
64 KiB and 1 MiB files passed write, copy, byte comparison and SHA-256 checks.
The simulator uses RAM and does not access physical disks.

See the [compatibility matrix](COMPATIBILITY-MATRIX.md) for the direction
overview. Use dedicated test media when checking storage.
