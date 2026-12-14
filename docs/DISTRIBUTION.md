# Distribution

MacUSBIP 0.1.49 is distributed as a universal macOS app and installer.

## Published artifacts

- MacUSBIP-0.1.49.pkg — Developer ID Installer signed, notarized, and stapled.
- MacUSBIP-0.1.49-app.zip — universal app signed with Developer ID, notarized, and stapled.
- MacUSBIP-0.1.49.sha256 — checksums for both downloads.
- GitHub tag v0.1.49 — source snapshot associated with the release.

## Requirements

The app supports macOS 14 or newer on Apple silicon and Intel. USB attachment uses Apple's authorized USB host-controller-interface entitlement. The matching Developer ID provisioning profile is embedded in the signed app and is not included in the repository as a standalone file.

The optional local USB/IP sharing service and temporary audio HAL installation require administrator authorization. The USB/IP service runs as root. The HAL plugin restarts Core Audio when installed or removed.

## Verify the downloads

After downloading, verify checksums with:

    shasum -a 256 -c MacUSBIP-0.1.49.sha256

The PKG and app are notarized and stapled. Gatekeeper can verify them locally with:

    spctl --assess --type install --verbose=2 MacUSBIP-0.1.49.pkg
    spctl --assess --type execute --verbose=2 "MacUSBIP.app"

Never publish signing keys, notary API keys, or provisioning-profile files separately.
