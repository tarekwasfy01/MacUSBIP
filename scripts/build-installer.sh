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
PACKAGE_SIGN_ARGS=()

if [[ ! -d "$APP" ]]; then
  echo "App bundle not found: $APP" >&2
  exit 2
fi
if [[ -z "$INSTALLER_ID" ]]; then
  if [[ "${ALLOW_UNSIGNED_INSTALLER:-no}" != "yes" ]]; then
    echo "Set INSTALLER_IDENTITY to sign, or ALLOW_UNSIGNED_INSTALLER=yes for a local test package." >&2
    exit 2
  fi
else
  PACKAGE_SIGN_ARGS=(--sign "$INSTALLER_ID" "${TIMESTAMP_ARGS[@]}" "${KEYCHAIN_ARGS[@]}")
fi

mkdir -p "$(dirname "$OUT")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macusbip-pkg.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT
COMPONENT="$WORK/MacUSBIP-component.pkg"

if [[ -n "$INSTALLER_ID" ]]; then
  pkgbuild \
    --component "$APP" \
    --scripts "$ROOT/Package/mac/pkg-scripts" \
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
else
  pkgbuild \
    --component "$APP" \
    --scripts "$ROOT/Package/mac/pkg-scripts" \
    --install-location /Applications \
    --identifier "$IDENTIFIER" \
    --version "$VERSION" \
    --ownership recommended \
    "$COMPONENT"

  productbuild \
    --package "$COMPONENT" \
    "$OUT"
fi

if [[ -n "$INSTALLER_ID" ]]; then
  pkgutil --check-signature "$OUT"
  echo "Built signed installer: $OUT"
else
  echo "Built unsigned local-test installer. Do not distribute this package."
  echo "Built local-test installer: $OUT"
fi
