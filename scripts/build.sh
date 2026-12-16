#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/USBIP Client.app"
TEMP="$ROOT/build/USBIP Client.building.app"
IDENTITY="${SIGN_IDENTITY:-}"
KEYCHAIN="${SIGN_KEYCHAIN:-}"
PROFILE="${SIGN_PROFILE:-}"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
ARCH="${BUILD_ARCH:-$(uname -m)}"
case "$ARCH" in
  x86_64) GO_ARCH=amd64 ;;
  arm64) GO_ARCH=arm64 ;;
  *) echo "Unsupported BUILD_ARCH: $ARCH" >&2; exit 2 ;;
esac
mkdir -p "$ROOT/build"
export GOCACHE="${GOCACHE:-$ROOT/build/go-cache-$GO_ARCH}"
export GOTOOLCHAIN="${GOTOOLCHAIN:-local}"
export GO111MODULE=off
mkdir -p "$ROOT/build/gopath/src/github.com/tarekwasfy01"
ln -sfn "$ROOT" "$ROOT/build/gopath/src/github.com/tarekwasfy01/MacUSBIP"
ARCHS="$ARCH" "$ROOT/scripts/build-server-core.sh"
GO="${GO:-$ROOT/tools/go1.27.4/bin/go}"
if [[ ! -x "$GO" ]]; then GO="$(command -v go || true)"; fi
if [[ -z "$GO" && -x /opt/homebrew/bin/go ]]; then GO=/opt/homebrew/bin/go; fi
if [[ -z "$GO" ]]; then echo "Go is required. Install Go or set GO=/path/to/go." >&2; exit 2; fi
rm -rf "$TEMP"
mkdir -p "$TEMP/Contents/MacOS" "$TEMP/Contents/Frameworks" "$TEMP/Contents/Resources" "$TEMP/Contents/Library/LaunchDaemons" "$TEMP/Contents/Library/Helpers"
BUILD_ARCH="$ARCH" "$ROOT/Audio/build-hal.sh" >/dev/null
ditto "$ROOT/build/audio-hal/MacUSBIPAudio.driver" "$TEMP/Contents/Resources/MacUSBIPAudio.driver"
ICONSET="$ROOT/build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
if [[ "${REGENERATE_APP_ICON:-0}" == "1" || ! -s "$ROOT/build/AppIcon-1024.png" ]]; then
  swift -module-cache-path "$ROOT/build/swift-cache" "$ROOT/scripts/make-icon.swift" "$ROOT/build/AppIcon-1024.png"
fi
for SIZE in 16 32 128 256 512; do
  sips -z "$SIZE" "$SIZE" "$ROOT/build/AppIcon-1024.png" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
done
sips -z 32 32 "$ROOT/build/AppIcon-1024.png" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
sips -z 64 64 "$ROOT/build/AppIcon-1024.png" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
sips -z 256 256 "$ROOT/build/AppIcon-1024.png" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 512 512 "$ROOT/build/AppIcon-1024.png" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 1024 1024 "$ROOT/build/AppIcon-1024.png" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
python3 - "$ROOT/build/AppIcon-1024.png" "$TEMP/Contents/Resources/AppIcon.icns" <<'PY'
import struct, sys
png = open(sys.argv[1], 'rb').read()
chunk = b'ic10' + struct.pack('>I', len(png) + 8) + png
open(sys.argv[2], 'wb').write(b'icns' + struct.pack('>I', len(chunk) + 8) + chunk)
PY
CGO_ENABLED=1 GOOS=darwin GOARCH="$GO_ARCH" CC=clang MACOSX_DEPLOYMENT_TARGET=14.0 \
  CGO_CFLAGS="-target $ARCH-apple-macos14.0 -isysroot $SDK" \
  CGO_LDFLAGS="-target $ARCH-apple-macos14.0 -isysroot $SDK" \
  GOPATH="$ROOT/build/gopath" "$GO" build -buildmode=c-shared -o "$TEMP/Contents/Frameworks/libUSBIPMac.dylib" github.com/tarekwasfy01/MacUSBIP/cmd/usbip-app
rm -f "$TEMP/Contents/Frameworks/libUSBIPMac.h"
cp "$ROOT/build/USBIPServerLibraries/libCommon.dylib" "$TEMP/Contents/Frameworks/"
cp "$ROOT/build/USBIPServerLibraries/libUSBIPDCore.dylib" "$TEMP/Contents/Frameworks/"
cp "$ROOT/build/USBIPServerLibraries/libCommon.dylib" "$TEMP/Contents/Library/Helpers/"
cp "$ROOT/build/USBIPServerLibraries/libUSBIPDCore.dylib" "$TEMP/Contents/Library/Helpers/"
swiftc -parse-as-library -module-cache-path "$ROOT/build/swift-cache" -I "$ROOT/build/USBIPServerModules" -target "$ARCH-apple-macos14.0" -sdk "$SDK" -framework SwiftUI -framework AppKit -framework IOKit -framework IOUSBHost -framework Network -framework Security -framework ServiceManagement -L "$ROOT/build/USBIPServerLibraries" -lUSBIPDCore -lCommon -L "$TEMP/Contents/Frameworks" -lUSBIPMac -Xlinker -rpath -Xlinker @executable_path/../Frameworks "$ROOT/App/USBIPMacApp.swift" -o "$TEMP/Contents/MacOS/USBIPMac"
swiftc -parse-as-library -module-cache-path "$ROOT/build/swift-cache" -I "$ROOT/build/USBIPServerModules" -target "$ARCH-apple-macos14.0" -sdk "$SDK" -framework IOKit -framework IOUSBHost -framework Network -framework Security -L "$ROOT/build/USBIPServerLibraries" -lUSBIPDCore -lCommon -Xlinker -rpath -Xlinker @executable_path/../../Frameworks "$ROOT/Server/USBIPMacServer.swift" -o "$TEMP/Contents/Library/Helpers/USBIPMacServer"
install_name_tool -add_rpath @executable_path "$TEMP/Contents/Library/Helpers/USBIPMacServer"
install_name_tool -change libUSBIPMac.dylib @rpath/libUSBIPMac.dylib "$TEMP/Contents/MacOS/USBIPMac"
cp "$ROOT/Package/mac/Info.plist" "$TEMP/Contents/Info.plist"
cp "$ROOT/Package/mac/com.tarekwqasfy.usbip.server.plist" "$TEMP/Contents/Library/LaunchDaemons/"
cp "$ROOT/Package/mac/com.tarekwqasfy.usbip.rootserver.plist" "$TEMP/Contents/Library/LaunchDaemons/"
cp "$ROOT/Package/mac/com.tarekwasfy.usbip.legacy-server.plist" "$TEMP/Contents/Resources/"
printf 'APPL????' > "$TEMP/Contents/PkgInfo"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable USBIPMac' "$TEMP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.tarekwqasfy.usbip' "$TEMP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName USBIP Client' "$TEMP/Contents/Info.plist"
if [[ -n "$IDENTITY" ]]; then
  SIGN_ARGS=(--force --sign "$IDENTITY")
  if [[ -n "$KEYCHAIN" ]]; then SIGN_ARGS+=(--keychain "$KEYCHAIN"); fi
  if [[ -n "$PROFILE" ]]; then
    if [[ ! -f "$PROFILE" ]]; then echo "SIGN_PROFILE does not exist: $PROFILE" >&2; exit 2; fi
    cp "$PROFILE" "$TEMP/Contents/embedded.provisionprofile"
    codesign "${SIGN_ARGS[@]}" --timestamp "$TEMP/Contents/Library/Helpers/USBIPMacServer"
    codesign "${SIGN_ARGS[@]}" --timestamp "$TEMP/Contents/Library/Helpers/libCommon.dylib"
    codesign "${SIGN_ARGS[@]}" --timestamp "$TEMP/Contents/Library/Helpers/libUSBIPDCore.dylib"
    codesign "${SIGN_ARGS[@]}" --timestamp "$TEMP/Contents/Frameworks/libCommon.dylib"
    codesign "${SIGN_ARGS[@]}" --timestamp "$TEMP/Contents/Frameworks/libUSBIPDCore.dylib"
    codesign "${SIGN_ARGS[@]}" --timestamp "$TEMP/Contents/Frameworks/libUSBIPMac.dylib"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Resources/MacUSBIPAudio.driver"
    codesign "${SIGN_ARGS[@]}" --options runtime --generate-entitlement-der --entitlements "$ROOT/Package/mac/USBHostController.entitlements" --timestamp "$TEMP"
  else
    # Developer ID distribution does not use a development profile. The root
    # daemon captures devices through IOUSBHostDevice.deviceCapture, so the GUI
    # app itself needs no restricted USB entitlement.
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Frameworks/libCommon.dylib"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Frameworks/libUSBIPDCore.dylib"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Frameworks/libUSBIPMac.dylib"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Library/Helpers/USBIPMacServer"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Library/Helpers/libCommon.dylib"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Library/Helpers/libUSBIPDCore.dylib"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP/Contents/Resources/MacUSBIPAudio.driver"
    codesign "${SIGN_ARGS[@]}" --options runtime --timestamp "$TEMP"
  fi
  codesign --verify --deep --strict "$TEMP"
fi
rm -rf "$OUT"
mv "$TEMP" "$OUT"
echo "Built $OUT"
