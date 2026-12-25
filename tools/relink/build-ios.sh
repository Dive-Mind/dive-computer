#!/bin/sh
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 DiveMind
#
# Builds LibDiveComputer.framework (libdivecomputer and the C bridge) from the sources of this folder, with the same
# settings as LibDiveComputer.podspec. Needs a Mac with Xcode.
#   sh tools/relink/build-ios.sh                    -> tools/relink/build/iphoneos/LibDiveComputer.framework
#   sh tools/relink/build-ios.sh iphonesimulator    -> the same for the iPhone simulator
set -eu
SDK=${1:-iphoneos}
HERE=$(cd "$(dirname "$0")" && pwd)
MODULE=$(cd "$HERE/../.." && pwd)
LIBDC="$MODULE/vendor/libdivecomputer"
OUT="$HERE/build/$SDK"
MIN=16.4
case "$SDK" in
  iphoneos) TARGET="arm64-apple-ios$MIN"; PLATFORM=iPhoneOS ;;
  iphonesimulator) TARGET="arm64-apple-ios$MIN-simulator"; PLATFORM=iPhoneSimulator ;;
  *) echo "Unknown SDK: $SDK (iphoneos or iphonesimulator)" >&2; exit 1 ;;
esac
CC=$(xcrun --sdk "$SDK" --find clang)
SYSROOT=$(xcrun --sdk "$SDK" --show-sdk-path)

rm -rf "$OUT"
mkdir -p "$OUT/obj" "$OUT/LibDiveComputer.framework"
for file in "$LIBDC"/src/*.c "$MODULE/common/dc_bridge.c"; do
  # The Windows serial transport is not used on the iPhone.
  case "$file" in *serial_win32.c) continue ;; esac
  "$CC" -c -target "$TARGET" -isysroot "$SYSROOT" -Os -g0 -w -fPIC -DHAVE_PTHREAD_H=1 -DENABLE_LOGGING=1 \
    -I"$MODULE/common/include" -I"$LIBDC/include" -I"$LIBDC/src" -I"$MODULE/common" \
    "$file" -o "$OUT/obj/$(basename "$file" .c).o"
done
"$CC" -dynamiclib -target "$TARGET" -isysroot "$SYSROOT" "$OUT"/obj/*.o \
  -install_name @rpath/LibDiveComputer.framework/LibDiveComputer \
  -compatibility_version 1 -current_version 1 \
  -o "$OUT/LibDiveComputer.framework/LibDiveComputer"
rm -rf "$OUT/obj"

cat > "$OUT/LibDiveComputer.framework/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>LibDiveComputer</string>
  <key>CFBundleIdentifier</key><string>org.cocoapods.LibDiveComputer</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>LibDiveComputer</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>0.10.0</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$PLATFORM</string></array>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>$MIN</string>
</dict>
</plist>
PLIST
echo "Built: $OUT/LibDiveComputer.framework"
