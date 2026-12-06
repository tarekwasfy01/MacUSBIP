# macOS distribution

## Developer ID app

Build the universal app with an Apple Developer ID Application identity:

```sh
SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" \
SIGN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db" \
./scripts/build-universal.sh
```

For USB host access, Apple must enable the IO USB Host Controller Interface capability for the App ID and issue a matching **Developer ID** provisioning profile. Pass that profile explicitly:

```sh
SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" \
SIGN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db" \
SIGN_PROFILE="/path/to/DeveloperID.provisionprofile" \
./scripts/build-universal.sh
```

The profile must match the app identifier and Developer ID certificate, include `com.apple.developer.usb.host-controller-interface`, and have `ProvisionsAllDevices`. A Development profile limited to registered Macs is not a substitute. Keep the profile out of source control; the build embeds it in the signed app.

## Signed installer package

```sh
INSTALLER_IDENTITY="Developer ID Installer: Example (TEAMID)" \
./scripts/build-installer.sh
```

`scripts/build-installer.sh` signs both the component package and the final product package. Verify with `pkgutil --check-signature`.

## Notarization

Use a local notarytool keychain profile. Never put API key contents or passwords in source control or shell history.

```sh
xcrun notarytool submit dist/MacUSBIP-0.1.32.pkg \
  --keychain-profile MacUSBIP-Notary --wait
xcrun stapler staple dist/MacUSBIP-0.1.32.pkg
xcrun stapler validate dist/MacUSBIP-0.1.32.pkg
```

Notarization confirms Apple's malware scan and signature policy; it does not grant restricted entitlements. Complete notarization and staple the ticket before publishing a binary release.
