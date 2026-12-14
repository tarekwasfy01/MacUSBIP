# Release checklist

For a public MacUSBIP release:

1. Update the version in Package/mac/Info.plist and record changes in CHANGELOG.md.
2. Run Go unit tests and the hardware smoke tests described in docs/TESTED-HARDWARE.md.
3. Build the universal app and HAL plugin for arm64 and x86_64.
4. Sign nested code and the app with Developer ID Application; embed only the authorized distribution profile.
5. Notarize and staple the app ZIP.
6. Build the PKG with Developer ID Installer; notarize and staple it.
7. Validate both signatures and Gatekeeper assessments.
8. Generate SHA-256 checksums.
9. Create a Git tag and release notes matching the exact artifacts. Upload the notarized PKG, app ZIP, checksum file, and current source archive.
10. Verify the release page, asset names, download links, and checksums from GitHub after publication.

Never include development profiles, signing certificates, private keys, temporary test bundles, local logs, or build caches.
