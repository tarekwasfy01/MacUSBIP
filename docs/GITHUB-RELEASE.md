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
2. The current Developer ID app and package have not been notarized.
   Their local signatures were also created without a trusted timestamp.
3. This workspace's GitHub connection does not expose repository creation or
   release-asset upload, and the checkout has no GitHub remote configured.

Do not upload the restricted development profile or claim public HID attach
support. Revisit this gate after Apple authorizes a distributable HCI
entitlement, the distribution build passes a clean-machine HID test, and a
GitHub API/CLI connection with repository and release permissions is available.

## Prepared local tag and assets

- **Tag:** `v0.1.32-alpha.1`
- **Release notes:** [docs/RELEASE-NOTES-0.1.32-alpha.1.md](RELEASE-NOTES-0.1.32-alpha.1.md)
- **Artifacts:** universal app ZIP, signed universal PKG, source ZIP, and
  `SHA256SUMS.txt` under the local `dist/MacUSBIP-0.1.32-alpha.1/` directory.

The signed binaries are local preparation artifacts only. Their presence does
not satisfy the HCI entitlement or notarization gates above.
