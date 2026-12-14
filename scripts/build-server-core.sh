#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODULES="$ROOT/build/USBIPServerModules"
LIBRARIES="$ROOT/build/USBIPServerLibraries"
CACHE="$ROOT/build/swift-cache"
SDK="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
TARGET="${ARCHS:-$(uname -m)}-apple-macos${MACOSX_DEPLOYMENT_TARGET:-14.0}"
mkdir -p "$MODULES" "$LIBRARIES" "$CACHE"
COMMON_SOURCES=()
CORE_SOURCES=()
while IFS= read -r source; do COMMON_SOURCES+=("$source"); done < <(find "$ROOT/Server/usbipd-peer/Sources/Common" -name '*.swift' -print | sort)
while IFS= read -r source; do CORE_SOURCES+=("$source"); done < <(find "$ROOT/Server/usbipd-peer/Sources/USBIPDCore" -name '*.swift' -print | sort)
OBJC_OBJECT="$LIBRARIES/USBHostBridge-$ARCHS.o"
clang -fobjc-arc -isysroot "$SDK" -target "$TARGET" \
  -c "$ROOT/Server/usbipd-peer/Sources/USBIPDCore/Device/USBHostBridge.m" -o "$OBJC_OBJECT"
swiftc -sdk "$SDK" -target "$TARGET" -swift-version 5 -module-cache-path "$CACHE" \
  -emit-library -emit-module -module-name Common "${COMMON_SOURCES[@]}" \
  -emit-module-path "$MODULES/Common.swiftmodule" -o "$LIBRARIES/libCommon.dylib" \
  -Xlinker -install_name -Xlinker @rpath/libCommon.dylib
swiftc -sdk "$SDK" -target "$TARGET" -swift-version 5 -module-cache-path "$CACHE" \
  -I "$MODULES" -L "$LIBRARIES" -lCommon \
  -framework IOKit -framework IOUSBHost -framework Network -framework Security \
  -emit-library -emit-module -module-name USBIPDCore "${CORE_SOURCES[@]}" "$OBJC_OBJECT" \
  -emit-module-path "$MODULES/USBIPDCore.swiftmodule" -o "$LIBRARIES/libUSBIPDCore.dylib" \
  -Xlinker -install_name -Xlinker @rpath/libUSBIPDCore.dylib \
  -Xlinker -rpath -Xlinker @loader_path
