#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${APP_PATH:-$ROOT/build/USBIP Client Universal.app}"
OUT="${PKG_OUT:-$ROOT/dist/MacUSBIP-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist").pkg}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
IDENTIFIER="${PKG_IDENTIFIER:-com.tarekwqasfy.usbip}"
INSTALLER_ID="${INSTALLER_IDENTITY:-}"
TIMESTAMP_ARGS=(--timestamp)
if [[ "${SIGN_TIMESTAMP:-yes}" == "none" ]]; then TIMESTAMP_ARGS=(--timestamp=none); fi
KEYCHAIN_ARGS=()
if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then KEYCHAIN_ARGS=(--keychain "$SIGN_KEYCHAIN"); fi

if [[ ! -d "$APP" ]]; then
  echo "App bundle not found: $APP" >&2
  exit 2
fi
if [[ -z "$INSTALLER_ID" ]]; then
  echo "Set INSTALLER_IDENTITY to the exact Developer ID Installer identity." >&2
  exit 2
fi

mkdir -p "$(dirname "$OUT")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macusbip-pkg.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT
COMPONENT="$WORK/MacUSBIP-component.pkg"

pkgbuild \
  --component "$APP" \
  --install-location /Applications \
  --identifier "$IDENTIFIER" \
  --version "$VERSION" \
  --ownership recommended \
  --sign "$INSTALLER_ID" \
  "${TIMESTAMP_ARGS[@]}" \
  "${KEYCHAIN_ARGS[@]}" \
  "$COMPONENT"

productbuild \
  --package "$COMPONENT" \
  --sign "$INSTALLER_ID" \
  "${TIMESTAMP_ARGS[@]}" \
  "${KEYCHAIN_ARGS[@]}" \
  "$OUT"

pkgutil --check-signature "$OUT"
echo "Built signed installer: $OUT"
