# MacUSBIP 0.1.32-alpha.1

Universal macOS 14+ alpha (`arm64` and `x86_64`).

## Included

- USB/IP server discovery, device listing, attach/detach, and local sharing.
- HID attachment demonstrated with a Logitech USB Optical Mouse on two development Macs.
- Developer ID signed and notarized installer with the HCI entitlement profile.

## Limitations

- Clean-machine HID attach has not yet been verified.
- USB mass storage failed enumeration in testing and is unsupported.
- Audio and other isochronous transfers are unsupported.
- USB/IP has no built-in encryption or peer authentication; use a trusted network.

## Download

The GitHub release includes the notarized universal PKG, source archive, and SHA-256 checksums. The standalone app ZIP is omitted. Do not distribute the separate development provisioning profile.
