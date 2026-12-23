#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
cp -R "build/Airthings Bar.app" "$staging/"
ln -s /Applications "$staging/Applications"
hdiutil create -ov -volname "Airthings Bar" -srcfolder "$staging" -format UDZO "build/Airthings-Bar-$version.dmg"
