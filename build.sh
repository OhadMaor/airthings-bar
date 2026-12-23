#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="build/Airthings Bar.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
for arch in arm64 x86_64; do
    xcrun swiftc -O -target "$arch-apple-macos13.0" main.swift -o "build/AirthingsBar-$arch"
done
xcrun lipo -create build/AirthingsBar-arm64 build/AirthingsBar-x86_64 -output "$app/Contents/MacOS/AirthingsBar"
codesign --force --sign - "$app"
echo "Built $app"
