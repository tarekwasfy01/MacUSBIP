# Release scope

MacUSBIP 0.1.58 is an early hardware-tested macOS USB/IP release candidate. The
current source includes USB/IP sharing, discovery, native USB attachment,
diagnostic CLI, and the Core Audio HAL bridge.

## Tested paths

- Cross-Mac Udisk 2.0 BOT storage mounted as exFAT in Finder with the installed
  0.1.56 client. GUI attach and file write, copy, rename, readback and SHA-256
  checks passed. The host helper version was not independently verified.
- MOTU M4 audio at 48 kHz, four input and four output channels through the
  temporary HAL plugin.
- Logitech USB Optical Mouse HID enumeration.

See [the hardware record](TESTED-HARDWARE.md) for the exact test boundaries.
The current source build requires its own hardware validation before claiming
that every previous result applies to this version.

## Limitations

Mass storage is experimental for other devices and filesystems. Eject before
detaching, and use backups or disposable media during testing. The transport
does not authenticate or encrypt USB/IP traffic. Use a trusted network.
