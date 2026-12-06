# MacUSBIP 0.1.32-alpha.1

This is a source-ready alpha build for macOS 14 and later, with universal
`arm64` and `x86_64` binaries.

## Scope

- USB/IP server discovery, device listing, attach/detach controls, and local
  USB/IP sharing.
- HID attachment has been demonstrated with a Logitech USB Optical Mouse on
  two registered development Macs using Apple's HCI Development profile.
- Audio and other isochronous transfers are out of scope.
- USB mass storage is out of scope and failed enumeration in the recorded
  flash-drive test.

## Distribution status

The app and installer are signed with Developer ID Application and Developer
ID Installer certificates and trusted Apple timestamps. The app embeds the
matching Developer ID profile with `ProvisionsAllDevices` and the restricted
USB host-controller interface entitlement. The app signature and installer
signature verify locally. They have not been notarized, and the HCI build has
not yet passed a clean-machine attach test. The separate Development profile
is excluded from the app, source archive, and release assets.

The public source can be built and reviewed under the licenses in this
repository. Keep the binary release as a draft until notarization and a
clean-machine HID attach test pass.

## Artifacts

- `MacUSBIP-0.1.32-alpha.1-macOS-universal.zip` — signed universal app bundle.
- `MacUSBIP-0.1.32-alpha.1-macOS-universal.pkg` — signed universal installer.
- `MacUSBIP-source-0.1.32-alpha.1.zip` — source and documentation archive.

Verify downloaded checksums against `SHA256SUMS.txt`. Package signing can be
checked with `pkgutil --check-signature`; app signing can be checked with
`codesign --verify --deep --strict --all-architectures`.
