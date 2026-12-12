#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out="${PICO_BUILD_DIR:-$PWD/dist}/ピコとお話し.app"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
cp mac/Info.plist "$out/Contents/"
cp mac/PicoVoiceWorker.py "$out/Contents/Resources/"
xcrun swiftc -O -module-cache-path "${TMPDIR:-/tmp}/pico-swift-module-cache" mac/*.swift -o "$out/Contents/MacOS/DeskRobot"
codesign --sign - --force "$out"
printf '%s\n' "$out"
