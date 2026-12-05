#!/bin/sh
set -eu
cd "$(dirname "$0")"
sh scripts/prepare-models.sh
bundle="Margin Demo.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources/web"
ditto Resources "$bundle/Resources/web"
cp Artwork/Margin.icns "$bundle/Resources/Margin.icns"
cp Info.plist "$bundle/Info.plist"
xcrun swiftc -swift-version 5 -target arm64-apple-macos13 -O Sources/*.swift -o "$bundle/MacOS/MarginDemo"
codesign --force --sign - "Margin Demo.app"
codesign --verify --strict "Margin Demo.app"
