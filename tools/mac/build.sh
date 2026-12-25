#!/bin/sh
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 DiveMind
# Outil d'essai sur Mac : cherche un ordinateur de plongée en Bluetooth et télécharge ses plongées,
# avec le même code que l'iPhone (libdivecomputer, le pont C et CoreBluetooth). Xcode n'est pas nécessaire :
# les outils en ligne de commande d'Apple suffisent.
#   sh modules/dive-computer/tools/mac/build.sh   → construit build/EssaiOrdinateur.app
#   open -W --stdout $(tty) --stderr $(tty) modules/dive-computer/tools/mac/build/EssaiOrdinateur.app
#     → recherche 60 s, puis télécharge les plongées du premier ordinateur trouvé
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
MODULE="$HERE/../.."
LIBDC="$MODULE/vendor/libdivecomputer"
OUT="$HERE/build"
mkdir -p "$OUT/obj"
FLAGS="-O1 -w -DHAVE_PTHREAD_H -DENABLE_LOGGING -I$MODULE/common/include -I$LIBDC/include -I$LIBDC/src -I$MODULE/common"
for file in "$LIBDC"/src/*.c "$MODULE/common/dc_bridge.c"; do
  case "$file" in *serial_win32.c) continue ;; esac
  clang -c $FLAGS "$file" -o "$OUT/obj/$(basename "$file" .c).o"
done
swiftc -O -import-objc-header "$MODULE/common/dc_bridge.h" \
  "$MODULE/ios/BleLink.swift" "$MODULE/ios/BluetoothCentral.swift" "$HERE/main.swift" "$OUT"/obj/*.o \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$HERE/Info.plist" \
  -o "$OUT/essai-ordinateur"
# macOS n'accorde le Bluetooth qu'à une app qui l'annonce : on emballe l'outil en petite app Mac.
APP="$OUT/EssaiOrdinateur.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
cp "$OUT/essai-ordinateur" "$APP/Contents/MacOS/essai-ordinateur"
codesign --force --sign - "$APP" >/dev/null
echo "Prêt : $APP"
echo "Lancer : open -W --stdout \$(tty) --stderr \$(tty) $APP"
