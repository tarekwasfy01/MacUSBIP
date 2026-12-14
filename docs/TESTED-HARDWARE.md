# Hardware test record

## USB audio — MOTU M4

- Link: Mac-to-Mac USB/IP audio transport using the MacUSBIP HAL plugin.
- Device: MOTU M4, USB Audio Class 2, VID 07fd, PID 0008.
- Audio format: 48 kHz, four input and four output channels.
- Endpoints: isochronous IN 0x81 and OUT 0x01.
- Result: device enumeration and audio profile selection succeeded. The attach stayed active during the observed smoke test; the USB/IP connection and HAL relay sockets remained open. Both isochronous directions completed transfers with zero reported IOKit/transfer errors during the recorded interval. A short 440 Hz test tone reached the HAL-to-USB/IP relay.
- Scope: confirms the tested MOTU M4 path. It does not certify every UAC interface, physical speaker audibility, all sample formats, or every macOS version.

## HID mouse

- Device: Logitech USB Optical Mouse, VID 046d, PID c077.
- Result: USB device and configuration descriptors completed; the receiving Mac enumerated both an IOUSBHostDevice and matching IOHIDDevice.
- Scope: this does not guarantee every HID report protocol or device.

## USB mass storage — unsupported

- Device: Udisk 2.0 flash drive.
- Result: enumeration did not complete in testing; the client reported error -71 / timeout.
- Status: excluded from this release. Do not use MacUSBIP 0.1.49 to attach disks or flash drives.

## Test caveats

Hardware results are limited to the devices and macOS configurations listed above. USB/IP does not encrypt or authenticate its network traffic; use only a trusted LAN or a separately secured network tunnel.
