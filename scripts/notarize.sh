#!/bin/bash
set -euo pipefail

# Notarize a signed MacUSBIP installer using a notarytool keychain profile.
# Create the profile once with:
#   xcrun notarytool store-credentials MacUSBIP-Notary
# Never put Apple API keys or passwords in this file.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${APP_PATH:-$ROOT/build/USBIP Client Universal.app}"
PKG="${PKG_PATH:-$ROOT/dist/MacUSBIP-0.1.32.pkg}"
PROFILE="${NOTARY_PROFILE:-}"
STAPLE="${STAPLE_TICKET:-yes}"

if [[ -z "$PROFILE" ]]; then
  echo "Set NOTARY_PROFILE to a profile stored in the macOS keychain." >&2
  echo "Example: NOTARY_PROFILE=MacUSBIP-Notary $0" >&2
  exit 2
fi
if [[ ! -d "$APP" ]]; then echo "App not found: $APP" >&2; exit 2; fi
if [[ ! -f "$PKG" ]]; then echo "PKG not found: $PKG" >&2; exit 2; fi

echo "Checking the signed app..."
codesign --verify --deep --strict --all-architectures "$APP"
echo "Checking the signed installer..."
pkgutil --check-signature "$PKG" >/dev/null

SUBMIT="$PKG"
echo "Submitting $SUBMIT to Apple notarization using keychain profile '$PROFILE'."
xcrun notarytool submit "$SUBMIT" \
  --keychain-profile "$PROFILE" \
  --wait

if [[ "$STAPLE" == "yes" ]]; then
  echo "Stapling the notarization ticket to the installer..."
  xcrun stapler staple "$PKG"
  xcrun stapler validate "$PKG"
fi

echo "Notarization completed: $PKG"
