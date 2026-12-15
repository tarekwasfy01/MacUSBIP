#!/bin/bash
set -euo pipefail

# Sign an already assembled universal app and notarize both app and installer.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${APP_PATH:?Set APP_PATH to the assembled USBIP Client.app}"
IDENTITY="${SIGN_IDENTITY:?Set SIGN_IDENTITY to a Developer ID Application identity}"
INSTALLER="${INSTALLER_IDENTITY:?Set INSTALLER_IDENTITY to a Developer ID Installer identity}"
PROFILE="${SIGN_PROFILE:?Set SIGN_PROFILE to the authorized Developer ID provisioning profile}"
NOTARY="${NOTARY_PROFILE:?Set NOTARY_PROFILE to the local notarytool keychain profile}"
KEYCHAIN="${SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
OUT="${RELEASE_DIR:-$ROOT/dist}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macusbip-notary.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"
test -f "$PROFILE"
test "$(basename "$APP")" = "USBIP Client.app" || { echo "App must be named USBIP Client.app for the installer" >&2; exit 2; }
for binary in Contents/MacOS/USBIPMac Contents/Library/Helpers/USBIPMacServer Contents/Frameworks/libUSBIPMac.dylib Contents/Resources/MacUSBIPAudio.driver/Contents/MacOS/MacUSBIPAudio; do
  lipo "$APP/$binary" -verify_arch x86_64 arm64
done
cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
for relative in \
  Contents/Resources/MacUSBIPAudio.driver \
  Contents/Frameworks/libCommon.dylib \
  Contents/Frameworks/libUSBIPDCore.dylib \
  Contents/Frameworks/libUSBIPMac.dylib \
  Contents/Library/Helpers/libCommon.dylib \
  Contents/Library/Helpers/libUSBIPDCore.dylib \
  Contents/Library/Helpers/USBIPMacServer \
  Contents/MacOS/USBIPMac; do
  codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --options runtime --timestamp "$APP/$relative"
done
codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --options runtime --timestamp \
  --generate-entitlement-der --entitlements "$ROOT/Package/mac/USBHostController.entitlements" "$APP"
codesign --verify --deep --strict --all-architectures "$APP"

set_search_list() {
  [[ -n "${SIGN_SEARCH_LIST_FILE:-}" ]] || return 0
  python3 - "$1" "$SIGN_SEARCH_LIST_FILE" "$KEYCHAIN" <<'PY'
import json, subprocess, sys
mode, path, signing_keychain = sys.argv[1:]
with open(path) as f:
    original = json.load(f)
subprocess.run(["security", "list-keychains", "-d", "user", "-s",
                *([signing_keychain] if mode == "sign" else original)], check=True)
PY
}

submit() {
  local file="$1" result="$2"
  set_search_list notary
  if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then
    xcrun notarytool submit "$file" --keychain-profile "$NOTARY" --keychain "$NOTARY_KEYCHAIN" --wait --output-format json > "$result"
  else
    xcrun notarytool submit "$file" --keychain-profile "$NOTARY" --wait --output-format json > "$result"
  fi
  python3 - "$result" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
print("Notary status:", r.get("status"), "submission:", r.get("id"))
if r.get("status") != "Accepted":
    raise SystemExit(1)
PY
}
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
submit "$WORK/app.zip" "$WORK/app-result.json"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
PKG="$OUT/MacUSBIP-$VERSION.pkg"
ZIP="$OUT/MacUSBIP-$VERSION-app.zip"
set_search_list sign
APP_PATH="$APP" PKG_OUT="$PKG" INSTALLER_IDENTITY="$INSTALLER" SIGN_KEYCHAIN="$KEYCHAIN" \
  "$ROOT/scripts/build-installer.sh"
submit "$PKG" "$WORK/pkg-result.json"
xcrun stapler staple "$PKG"
xcrun stapler validate "$PKG"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd "$OUT" && shasum -a 256 "MacUSBIP-$VERSION.pkg" "MacUSBIP-$VERSION-app.zip" > "SHA256SUMS-$VERSION.txt")
pkgutil --check-signature "$PKG"
spctl --assess --type execute --verbose=2 "$APP"
spctl --assess --type install --verbose=2 "$PKG"
echo "Notarized artifacts ready in $OUT"
