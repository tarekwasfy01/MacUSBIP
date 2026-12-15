#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GO="${GO:-$ROOT/tools/go1.27.4/bin/go}"
if [[ ! -x "$GO" ]]; then GO="$(command -v go || true)"; fi
if [[ -z "$GO" || ! -x "$GO" ]]; then echo "Go is required; set GO=/path/to/go." >&2; exit 2; fi
BASE="$ROOT/build/UniversalSlices"
OUT="$ROOT/build/USBIP Client Universal.app"
OUT="${UNIVERSAL_OUT:-$OUT}"
TEMP="${OUT%.app}.building.app"
rm -rf "$BASE" "$TEMP"
mkdir -p "$BASE"
for ARCH in x86_64 arm64; do
  echo "Building $ARCH..."
  BUILD_ARCH="$ARCH" GO="$GO" SIGN_IDENTITY= SIGN_PROFILE= SIGN_KEYCHAIN= "$ROOT/scripts/build.sh"
  ditto "$ROOT/build/USBIP Client.app" "$BASE/$ARCH.app"
done
ditto "$BASE/arm64.app" "$TEMP"
HAL_DRIVER="Contents/Resources/MacUSBIPAudio.driver/Contents/MacOS/MacUSBIPAudio"
lipo -create "$BASE/x86_64.app/$HAL_DRIVER" "$BASE/arm64.app/$HAL_DRIVER" -output "$TEMP/$HAL_DRIVER"
lipo "$TEMP/$HAL_DRIVER" -verify_arch x86_64 arm64
codesign --force --sign - --timestamp=none "$TEMP/Contents/Resources/MacUSBIPAudio.driver"
for RELATIVE in \
  Contents/MacOS/USBIPMac \
  Contents/Library/Helpers/USBIPMacServer \
  Contents/Library/Helpers/libCommon.dylib \
  Contents/Library/Helpers/libUSBIPDCore.dylib \
  Contents/Frameworks/libUSBIPMac.dylib \
  Contents/Frameworks/libCommon.dylib \
  Contents/Frameworks/libUSBIPDCore.dylib; do
  lipo -create "$BASE/x86_64.app/$RELATIVE" "$BASE/arm64.app/$RELATIVE" \
    -output "$TEMP/$RELATIVE"
  lipo "$TEMP/$RELATIVE" -verify_arch x86_64 arm64
done
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
  if [[ "${SIGN_TIMESTAMP:-yes}" == "none" ]]; then
    TIMESTAMP_ARGS=(--timestamp=none)
  else
    TIMESTAMP_ARGS=(--timestamp)
  fi
  if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then SIGN_ARGS+=(--keychain "$SIGN_KEYCHAIN"); fi
  if [[ -n "${SIGN_PROFILE:-}" ]]; then
    if [[ ! -f "$SIGN_PROFILE" ]]; then echo "SIGN_PROFILE does not exist: $SIGN_PROFILE" >&2; exit 2; fi
    cp "$SIGN_PROFILE" "$TEMP/Contents/embedded.provisionprofile"
  fi
  for RELATIVE in Contents/Frameworks/libCommon.dylib Contents/Frameworks/libUSBIPDCore.dylib Contents/Frameworks/libUSBIPMac.dylib Contents/Library/Helpers/libCommon.dylib Contents/Library/Helpers/libUSBIPDCore.dylib Contents/Library/Helpers/USBIPMacServer Contents/MacOS/USBIPMac; do
    if [[ -n "${SIGN_PROFILE:-}" ]]; then
      codesign "${SIGN_ARGS[@]}" --options runtime "${TIMESTAMP_ARGS[@]}" "$TEMP/$RELATIVE"
    else
      codesign "${SIGN_ARGS[@]}" --options runtime "${TIMESTAMP_ARGS[@]}" "$TEMP/$RELATIVE"
    fi
  done
  if [[ -n "${SIGN_PROFILE:-}" ]]; then
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Resources/MacUSBIPAudio.driver"
  else
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Resources/MacUSBIPAudio.driver"
  fi
  if [[ -n "${SIGN_PROFILE:-}" ]]; then
    codesign "${SIGN_ARGS[@]}" --options runtime "${TIMESTAMP_ARGS[@]}" --generate-entitlement-der --entitlements "$ROOT/Package/mac/USBHostController.entitlements" "$TEMP"
  else
    codesign "${SIGN_ARGS[@]}" --options runtime "${TIMESTAMP_ARGS[@]}" "$TEMP"
  fi
  codesign --verify --deep --strict --all-architectures "$TEMP"
fi
rm -rf "$OUT"
mv "$TEMP" "$OUT"
echo "Built universal app: $OUT"
