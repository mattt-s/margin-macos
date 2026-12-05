#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
scratch=$(mktemp -d)
bundle="$scratch/Margin Verification.app"
ditto "${1:-.build/Margin Development.app}" "$bundle"
plutil -replace CFBundleIdentifier -string "local.margin.native-test.$(uuidgen)" "$bundle/Contents/Info.plist"
swiftc -swift-version 5 -O -target arm64-apple-macos13 Tests/Integration/main.swift Sources/AppDelegate.swift Sources/Reader.swift Sources/Speech.swift Sources/Store.swift Sources/Views.swift Sources/Ollama.swift Sources/PartialResult.swift -o "$bundle/Contents/MacOS/Margin"
codesign --force --sign - "$bundle"
python3 Tests/Integration/fixture.py "$scratch/port" >"$scratch/fixture.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; rm -rf "$scratch"' EXIT
for i in $(seq 1 100); do [ -f "$scratch/port" ] && break; sleep .1; done
"$bundle/Contents/MacOS/Margin" "$scratch/data" "http://127.0.0.1:$(cat "$scratch/port")"
