# macOS distribution

## Developer ID app

Build the universal app with an Apple Developer ID Application identity:

```sh
SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" \
SIGN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db" \
./scripts/build-universal.sh
```

This signing path deliberately does not embed a Development profile. It also cannot claim the restricted HCI entitlement unless a matching Developer ID provisioning profile authorizing HCI is available. The Development profile used for local HID validation is not a substitute and must not be copied into a public artifact.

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

Notarization confirms Apple's malware scan and signature policy; it does not grant restricted entitlements. A notarized Developer ID build without HCI authorization still cannot attach USB devices through the virtual host controller.
