#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/Migration.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/PlugIns" "$scratch/data"
cp Info.plist "$bundle/Contents/"
plutil -replace CFBundleIdentifier -string "local.margin.migration-test.$(uuidgen)" "$bundle/Contents/Info.plist"
xcrun swiftc -swift-version 5 -target arm64-apple-macos13 -O -emit-library Legacy/Importer.swift Sources/AssetServer.swift Sources/Store.swift -o "$bundle/Contents/PlugIns/LegacyImporter.dylib"
swiftc -swift-version 5 -O Tests/Migration/main.swift Sources/AssetServer.swift Sources/Store.swift -o "$bundle/Contents/MacOS/Margin"
codesign -fs - "$bundle"
"$bundle/Contents/MacOS/Margin" seed "$scratch/data"
"$bundle/Contents/MacOS/Margin" import "$scratch/data"
"$bundle/Contents/MacOS/Margin" import "$scratch/data"
