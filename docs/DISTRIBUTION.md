# Distribution and signing

MacUSBIP targets macOS 14 or newer on Apple silicon and Intel. Native USB
attachment requires Apple's authorized USB host-controller-interface
entitlement and its matching Developer ID provisioning profile. The public
source contains the entitlement declaration but no private signing material or
standalone provisioning profile.

## Build

Install Xcode command line tools and Go 1.25 or newer. The scripts use `GO`
when set, or find Go on PATH.

```sh
go test ./...
./scripts/build.sh
./scripts/build-universal.sh
```

These default builds are for development. A signed universal build requires a
Developer ID Application identity and matching authorized profile.

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
SIGN_PROFILE="/path/to/authorized-developer-id.provisionprofile" \
./scripts/build-universal.sh
```

Use a locally authorized signing identity. Never commit a profile, key,
password or keychain. The build script signs nested libraries, helper, HAL
plugin and app in dependency order. Verify both architectures and the app
signature with `lipo` and `codesign`.

## Sign an assembled universal app

The release helper signs the assembled app and submits both the app ZIP and
installer to Apple. It requires the authorized local signing identities,
profile and notarytool keychain profile. Run it in a local user session with
access to the signing keychain.

```sh
APP_PATH="/path/to/USBIP Client.app" \
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
INSTALLER_IDENTITY="Developer ID Installer: Your Name (TEAMID)" \
SIGN_PROFILE="/path/to/authorized-developer-id.provisionprofile" \
NOTARY_PROFILE="your-local-profile" ./scripts/sign-and-notarize.sh
```

The app must be named `USBIP Client.app` for the installer. The helper stops
if signing, notarization, stapling or validation fails. It never publishes to
GitHub.

## Notarize and package

1. Submit a ZIP of the signed app to Apple using a locally stored notarytool
   keychain profile. Wait for an Accepted result, staple the app, and validate it.
2. Build the installer with the Developer ID Installer identity. The PKG
   installs the app and copies the signed root helper and LaunchDaemon.
3. Submit the PKG to Apple, staple it, and validate its signature and ticket.
4. Create a fresh ZIP from the stapled app and calculate SHA-256 checksums.
5. Check Gatekeeper assessments for the app and installer.

```sh
INSTALLER_IDENTITY="Developer ID Installer: Your Name (TEAMID)" \
APP_PATH="/path/to/USBIP Client.app" \
PKG_OUT="dist/MacUSBIP-VERSION.pkg" ./scripts/build-installer.sh

APP_PATH="/path/to/USBIP Client.app" PKG_PATH="dist/MacUSBIP-VERSION.pkg" \
NOTARY_PROFILE="your-local-profile" ./scripts/notarize.sh
```

The notarization script submits and staples the PKG. Notarize and staple the
app separately before creating its final ZIP. The installer may defer
LaunchDaemon registration until the user starts the server in the app.

## Publication

Publish only after the release owner approves the exact artifacts. Tag the
matching source commit and upload the notarized PKG, stapled app ZIP and
checksums. GitHub generates source archives from the tag. Never upload
credentials, profiles, temporary logs, or unsigned diagnostic builds.

See [GitHub release checklist](GITHUB-RELEASE.md) and
[security notes](SECURITY.md).
