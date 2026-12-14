#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build/audio-hal"
ARCH="${BUILD_ARCH:-$(uname -m)}"
case "$ARCH" in arm64|x86_64) ;; *) echo "Unsupported architecture: $ARCH" >&2; exit 2 ;; esac
mkdir -p "$BUILD/MacUSBIPAudio.driver/Contents/MacOS"
SOURCES=("$ROOT/Audio/HAL/Driver.cpp")
while IFS= read -r source; do SOURCES+=("$source"); done < <(find "$ROOT/ThirdParty/libASPL/src" -maxdepth 1 -name '*.cpp' -print | sort)
xcrun clang++ -std=c++17 -O2 -fvisibility=hidden -arch "$ARCH" \
  -mmacosx-version-min=14.0 -I "$ROOT/ThirdParty/libASPL/include" \
  "${SOURCES[@]}" -bundle -framework CoreFoundation -framework CoreAudio \
  -o "$BUILD/MacUSBIPAudio.driver/Contents/MacOS/MacUSBIPAudio"
sed \
  -e 's|${MACOSX_BUNDLE_EXECUTABLE_NAME}|MacUSBIPAudio|g' \
  -e 's|${MACOSX_BUNDLE_GUI_IDENTIFIER}|com.tarekwasfy.usbip.audio|g' \
  -e 's|${MACOSX_BUNDLE_BUNDLE_NAME}|MacUSBIP Audio|g' \
  -e 's|${MACOSX_BUNDLE_SHORT_VERSION_STRING}|0.1.0|g' \
  -e 's|${MACOSX_BUNDLE_BUNDLE_VERSION}|0.1.0|g' \
  -e 's|${DRIVER_UID}|9D7463A1-4167-45C3-B33E-43CF7F15513B|g' \
  -e 's|${DRIVER_ENTRYPOINT}|MacUSBIPAudioEntryPoint|g' \
  "$ROOT/Audio/HAL/Info.plist.in" > "$BUILD/MacUSBIPAudio.driver/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$BUILD/MacUSBIPAudio.driver"
echo "Built: $BUILD/MacUSBIPAudio.driver ($ARCH, ad-hoc signed)"
