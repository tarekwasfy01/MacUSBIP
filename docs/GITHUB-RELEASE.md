# GitHub repository and release metadata

## Repository setup

- **Title:** `MacUSBIP - Usb/IP client for MacOS`
- **Suggested repository name:** `MacUSBIP`
- **Description:** `Native macOS USB/IP client and server for sharing USB devices over a trusted LAN.`
- **Topics:** `macos`, `usbip`, `usb`, `hid`, `swift`, `golang`
- **License:** BSD-2-Clause for original client code; separately licensed
  subtrees and adapted files retain their own notices.

## Current release gate

The source tree and local signed artifacts are prepared, but this build is not
ready to be advertised as an attach-capable public alpha:

1. The HID attach passed only with the Apple Development profile on registered
   test Macs. The Developer ID app has no HCI entitlement, so its attach path
   is not generally authorized.
2. The current Developer ID app and package have trusted timestamps but have
   not been notarized.

The source repository can be public with this limitation stated clearly. Keep
the binary release as a draft until Apple authorizes a distributable HCI
entitlement and the distribution build passes a clean-machine HID test. Never
upload the restricted development profile or claim public HID attach support
before then.

## Prepared local tag and assets

- **Tag:** `v0.1.32-alpha.1`
- **Release notes:** [docs/RELEASE-NOTES-0.1.32-alpha.1.md](RELEASE-NOTES-0.1.32-alpha.1.md)
- **Artifacts:** universal app ZIP, signed universal PKG, source ZIP, and
  `SHA256SUMS.txt` under the local `dist/MacUSBIP-0.1.32-alpha.1/` directory.

The signed binaries are preparation artifacts. Their presence does not satisfy
the HCI entitlement or notarization gates above.
