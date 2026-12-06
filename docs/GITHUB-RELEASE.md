# GitHub repository and release metadata

## Repository

- **Title:** MacUSBIP - Usb/IP client for MacOS
- **Repository:** [tarekwasfy01/MacUSBIP](https://github.com/tarekwasfy01/MacUSBIP)
- **Description:** Native macOS USB/IP client and server for sharing USB devices over a trusted LAN.
- **Topics:** macos, usbip, usb, hid, swift, golang
- **License:** BSD-2-Clause for original code; third-party components retain their upstream licenses.

## Published alpha

- **Tag:** `v0.1.32-alpha.1`
- **Release:** https://github.com/tarekwasfy01/MacUSBIP/releases/tag/v0.1.32-alpha.1
- **Installer:** Developer ID signed and notarized universal PKG. Its stapled ticket was validated with `xcrun stapler validate`.
- **Source:** Current source archive attached to the GitHub release.
- **Checksums:** `SHA256SUMS.txt` is attached to the release.

The standalone app ZIP is intentionally omitted. HID attach has been demonstrated on two development Macs; a clean-machine test remains outstanding. USB mass storage, audio, and isochronous transfers are unsupported. Never publish the separate development provisioning profile.
