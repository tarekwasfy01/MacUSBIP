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

The app and installer in this local build are signed with Developer ID
Application and Developer ID Installer certificates. Their signatures have no
trusted timestamp, and they have not been notarized. The app does not include Apple's restricted USB host-controller
interface entitlement because the available profile only authorizes the
development test Macs. As a result, this Developer ID build must not be
advertised as able to attach HID devices on arbitrary Macs. The development
profile is intentionally excluded from the app, source archive, and release
assets.

The public source can be built and reviewed under the licenses in this
repository. Do not install this binary expecting remote HID enumeration until
Apple authorizes a distributable HCI entitlement and a clean-machine test
passes.

## Artifacts

- `MacUSBIP-0.1.32-alpha.1-macOS-universal.zip` — signed universal app bundle.
- `MacUSBIP-0.1.32-alpha.1-macOS-universal.pkg` — signed universal installer.
- `MacUSBIP-source-0.1.32-alpha.1.zip` — source and documentation archive.

Verify downloaded checksums against `SHA256SUMS.txt`. Package signing can be
checked with `pkgutil --check-signature`; app signing can be checked with
`codesign --verify --deep --strict --all-architectures`.
