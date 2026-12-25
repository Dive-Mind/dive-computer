#!/bin/sh
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 DiveMind
#
# Makes the archive that DiveMind owes to whoever wants to replace the library (LGPL 2.1, section 6): the app exactly as
# compiled, without its signature nor its provisioning profile. Runs on Linux too.
#   sh tools/relink/archive-ios.sh DiveMind.ipa DiveMind-unsigned.ipa
set -eu
[ $# -eq 2 ] || { echo "Usage: archive-ios.sh SIGNED.ipa UNSIGNED.ipa" >&2; exit 1; }
case "$2" in /*) OUTPUT=$2 ;; *) OUTPUT=$PWD/$2 ;; esac
[ ! -e "$OUTPUT" ] || { echo "Already exists: $OUTPUT" >&2; exit 1; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
unzip -q "$1" -d "$WORK"
set -- "$WORK"/Payload/*.app
APP=$1
[ -f "$APP/Frameworks/LibDiveComputer.framework/LibDiveComputer" ] || {
  echo "LibDiveComputer.framework is not a separate library in this app" >&2; exit 1; }
# A copy downloaded from the App Store is encrypted by Apple, and nobody can sign it again.
[ ! -d "$APP/SC_Info" ] || { echo "This app comes from the App Store: use the one that was sent to Apple" >&2; exit 1; }
find "$APP" -name _CodeSignature -type d -prune -exec rm -rf {} +
find "$APP" -name embedded.mobileprovision -type f -exec rm -f {} +
(cd "$WORK" && zip -qry out.zip Payload)
mv "$WORK/out.zip" "$OUTPUT"
echo "Ready: $OUTPUT"
