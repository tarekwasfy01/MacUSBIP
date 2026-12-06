# GitHub repository and release metadata

## Repository setup

- **Title:** `MacUSBIP - Usb/IP client for MacOS`
- **Suggested repository name:** `MacUSBIP`
- **Description:** `Native macOS USB/IP client and server for sharing USB devices over a trusted LAN.`
- **Topics:** `macos`, `usbip`, `usb`, `hid`, `swift`, `golang`
- **License:** BSD-2-Clause for original client code; separately licensed
  subtrees and adapted files retain their own notices.

## Current release gate

The source tree and signed artifacts are prepared, but this build is not ready
to be advertised as an attach-capable public alpha:

1. The Developer ID app now embeds an all-devices Developer ID profile with the
   HCI entitlement. A clean-machine HID attach test is still required.
2. The Developer ID app and package have trusted timestamps but have not been
   notarized.

The source repository can be public with these limitations stated clearly.
Keep the binary release as a draft until notarization and a clean-machine HID
attach test pass. Never upload the development profile; the signed app embeds
the Developer ID profile required for its HCI entitlement.

## Prepared local tag and assets

- **Tag:** `v0.1.32-alpha.1`
- **Release notes:** [docs/RELEASE-NOTES-0.1.32-alpha.1.md](RELEASE-NOTES-0.1.32-alpha.1.md)
- **Artifacts:** universal app ZIP, signed universal PKG, source ZIP, and
  `SHA256SUMS.txt` under the local `dist/MacUSBIP-0.1.32-alpha.1/` directory.

The signed binaries are preparation artifacts. Their signatures include the
HCI entitlement; notarization and clean-machine verification remain release
gates.
