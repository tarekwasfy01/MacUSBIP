#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/USBIP Client.app"
TEMP="$ROOT/build/USBIP Client.building.app"
IDENTITY="${SIGN_IDENTITY:-}"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$ROOT/build"
export GOCACHE="${GOCACHE:-$ROOT/build/go-cache}"
export GOTOOLCHAIN="${GOTOOLCHAIN:-local}"
GO="${GO:-$(command -v go || true)}"
if [[ -z "$GO" && -x /opt/homebrew/bin/go ]]; then GO=/opt/homebrew/bin/go; fi
if [[ -z "$GO" ]]; then echo "Go is required. Install Go or set GO=/path/to/go." >&2; exit 2; fi
rm -rf "$TEMP"
mkdir -p "$TEMP/Contents/MacOS" "$TEMP/Contents/Frameworks"
CGO_ENABLED=1 "$GO" build -buildmode=c-shared -o "$TEMP/Contents/Frameworks/libUSBIPMac.dylib" "$ROOT/cmd/usbip-app"
rm -f "$TEMP/Contents/Frameworks/libUSBIPMac.h"
swiftc -parse-as-library -module-cache-path "$ROOT/build/swift-cache" -target "$(uname -m)-apple-macos14.0" -sdk "$SDK" -framework SwiftUI -L "$TEMP/Contents/Frameworks" -lUSBIPMac -Xlinker -rpath -Xlinker @executable_path/../Frameworks "$ROOT/App/USBIPMacApp.swift" -o "$TEMP/Contents/MacOS/USBIPMac"
cp "$ROOT/Package/mac/Info.plist" "$TEMP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable USBIPMac' "$TEMP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.tarekwasfy.usbipmac' "$TEMP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName USBIP Client' "$TEMP/Contents/Info.plist"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" --entitlements "$ROOT/Package/mac/USBHostController.entitlements" --timestamp=none "$TEMP"
fi
rm -rf "$OUT"
mv "$TEMP" "$OUT"
echo "Built $OUT"
