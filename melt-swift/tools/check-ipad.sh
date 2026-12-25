#!/bin/sh
# Runs the iPad app in a window on this Mac (Mac Catalyst): fingers, layouts, the tutorial, files. Pictures go to the folder.
#   tools/check-ipad.sh <folder for the pictures>
# An iPad or its simulator is not needed. What only they can show, such as the system's file picker, is not checked.
set -eu
mkdir -p "$1"
OUT=$(cd "$1" && pwd)
cd "$(dirname "$0")/../ipad"
xcodebuild -project MeltPad.xcodeproj -scheme MeltPad -configuration Release -destination 'platform=macOS,arch=arm64,variant=Mac Catalyst' \
    -derivedDataPath ../.build/ipad CODE_SIGNING_ALLOWED=NO -quiet build
APP=../.build/ipad/Build/Products/Release-maccatalyst/MeltPad.app
codesign --force --sign - "$APP"
# a window behind the others: it is drawn, and whoever works at this Mac is not disturbed
: > "$OUT/log.txt"
open -g -n -W --env MELT_PAD_LOOK="$OUT" --stdout "$OUT/log.txt" --stderr "$OUT/errors.txt" "$APP"
cat "$OUT/log.txt"
tail -n 1 "$OUT/log.txt" | grep -q '^every step worked$'
