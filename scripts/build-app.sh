#!/bin/bash
# Builds dist/Tether.app from the Swift package.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
app="dist/Tether.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/Tether "$app/Contents/MacOS/Tether"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app" >/dev/null 2>&1
echo "Built $app"
