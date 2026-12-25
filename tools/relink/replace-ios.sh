#!/bin/sh
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 DiveMind
#
# Puts another LibDiveComputer.framework into the DiveMind app and signs the result again. Needs a Mac with Xcode.
#   iPhone:    sh tools/relink/replace-ios.sh DiveMind-unsigned.ipa LibDiveComputer.framework DiveMind-modified.ipa \
#                --identity "Apple Development: you@example.com (XXXXXXXXXX)" --profile your.mobileprovision
#   Simulator: sh tools/relink/replace-ios.sh DiveMind.app LibDiveComputer.framework DiveMind-modified.app
set -eu
usage() { echo "Usage: replace-ios.sh APP.ipa|APP.app LibDiveComputer.framework OUTPUT [--identity NAME --profile FILE]" >&2; exit 1; }
[ $# -ge 3 ] || usage
INPUT=$1; FRAMEWORK=${2%/}; OUTPUT=$3; shift 3
IDENTITY=-; PROFILE=
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --identity) IDENTITY=$2 ;;
    --profile) PROFILE=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -f "$FRAMEWORK/LibDiveComputer" ] || { echo "Not a LibDiveComputer.framework: $FRAMEWORK" >&2; exit 1; }
[ ! -e "$OUTPUT" ] || { echo "Already exists: $OUTPUT" >&2; exit 1; }
[ "$IDENTITY" = - ] || [ -n "$PROFILE" ] || { echo "An iPhone also needs --profile" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
case "$INPUT" in
  *.ipa) /usr/bin/ditto -x -k "$INPUT" "$WORK" ;;
  *) mkdir "$WORK/Payload"; cp -R "${INPUT%/}" "$WORK/Payload/" ;;
esac
set -- "$WORK"/Payload/*.app
APP=$1
OLD="$APP/Frameworks/LibDiveComputer.framework"
[ -d "$OLD" ] || { echo "This app does not contain LibDiveComputer.framework" >&2; exit 1; }

# The app only starts if the new library still offers every function the old one offered to it.
symbols() { nm -gU "$1/LibDiveComputer" | awk '$3 ~ /^_dcb_/ { print $3 }' | sort; }
symbols "$OLD" > "$WORK/old"; symbols "$FRAMEWORK" > "$WORK/new"
MISSING=$(comm -23 "$WORK/old" "$WORK/new")
[ -z "$MISSING" ] || { echo "The new library lacks:" $MISSING >&2; exit 1; }
platform() { vtool -show-build "$1/LibDiveComputer" | awk '$1 == "platform" { print $2; exit }'; }
[ "$(platform "$OLD")" = "$(platform "$FRAMEWORK")" ] || {
  echo "The new library is built for $(platform "$FRAMEWORK"), the app for $(platform "$OLD")" >&2; exit 1; }

rm -rf "$OLD"
cp -R "$FRAMEWORK" "$OLD"

set --
if [ -n "$PROFILE" ]; then
  # The signature carries the rights and the identifier that your own provisioning profile allows.
  cp "$PROFILE" "$APP/embedded.mobileprovision"
  security cms -D -i "$PROFILE" > "$WORK/profile.plist"
  plutil -extract Entitlements xml1 -o "$WORK/entitlements.plist" "$WORK/profile.plist"
  PREFIX=$(plutil -extract ApplicationIdentifierPrefix.0 raw "$WORK/profile.plist")
  ID=$(/usr/libexec/PlistBuddy -c 'Print :application-identifier' "$WORK/entitlements.plist")
  ID=${ID#"$PREFIX".}
  case "$ID" in
    *'*') ID=$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist").modified
          /usr/libexec/PlistBuddy -c "Set :application-identifier $PREFIX.$ID" "$WORK/entitlements.plist" ;;
  esac
  plutil -replace CFBundleIdentifier -string "$ID" "$APP/Info.plist"
  set -- --entitlements "$WORK/entitlements.plist"
fi
find "$APP/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) \
  -exec codesign --force --sign "$IDENTITY" --timestamp=none {} +
codesign --force --sign "$IDENTITY" --timestamp=none "$@" "$APP"
codesign --verify --deep --strict "$APP"

case "$OUTPUT" in
  *.ipa) (cd "$WORK" && /usr/bin/zip -qry out.zip Payload) && mv "$WORK/out.zip" "$OUTPUT" ;;
  *) mv "$APP" "$OUTPUT" ;;
esac
echo "Ready: $OUTPUT"
