#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="build/Airthings Bar.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
xcrun swiftc -O -target "$(uname -m)-apple-macos13.0" main.swift -o "$app/Contents/MacOS/AirthingsBar"
codesign --force --sign - "$app"
echo "Built $app"
