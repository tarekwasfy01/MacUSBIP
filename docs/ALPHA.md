# Release scope

MacUSBIP 0.1.49 is an early hardware-tested release for supported USB/IP device paths.

## Supported and tested

- USB/IP server discovery, device listing, local sharing, attach, and detach.
- USB HID attach for the tested Logitech USB Optical Mouse.
- Mac-to-Mac USB Audio Class transport through a temporary Core Audio HAL plugin, tested with a MOTU M4 at 48 kHz and four input/output channels.
- GUI and diagnostic CLI using the same Go transfer engine.

## Not supported

- USB mass storage. The Udisk 2.0 flash-drive test did not complete enumeration.
- A blanket compatibility claim for all HID devices, USB audio interfaces, or isochronous endpoints.
- Encrypted or authenticated USB/IP sessions.

The release is Developer ID signed and notarized. The app embeds Apple's authorized HCI distribution profile. HAL installation and the optional USB/IP sharing daemon require macOS administrator authorization.
