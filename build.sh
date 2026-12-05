#!/bin/sh
set -eu
cd "$(dirname "$0")"
root=$PWD
target="$root/Margin.app"
identifier=local.margin.ShortcutDemo
name=Margin
if [ "${1:-}" = "--development" ]; then
    target="$root/.build/Margin Development.app"
    identifier=local.margin.NativeDevelopment
elif [ "${1:-}" = "--native" ]; then
    target="$root/Margin-Native.app"
    identifier=local.margin.NativeDevelopment
    name=Margin-Native
elif [ "$#" -ne 0 ]; then
    echo 'usage: ./build.sh [--development|--native]' >&2; exit 2
fi
mkdir -p .build
deps=${MARGIN_NATIVE_DEPS:-"$root/.build/dependencies"}
mkdir -p "$deps"
deps=$(cd "$deps" && pwd)
sh scripts/prepare-native.sh "$deps"
sh scripts/prepare-models.sh fp32
fp32="$deps/fp32"
mkdir -p "$fp32"
sh scripts/prepare-fp32.sh "$fp32"
pkg="$deps/sherpa-onnx-v1.12.20-osx-universal2-shared"
model="$deps/kokoro-int8-multi-lang-v1_0"
stage=$(mktemp -d "$root/.build/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Margin.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources/Kokoro" "$bundle/Frameworks" "$bundle/PlugIns"
cp Info.plist "$bundle/Info.plist"
plutil -replace CFBundleIdentifier -string "$identifier" "$bundle/Info.plist"
plutil -replace CFBundleDisplayName -string "$name" "$bundle/Info.plist"
plutil -replace CFBundleName -string "$name" "$bundle/Info.plist"
cp Artwork/Margin.icns Schema/*.json "$bundle/Resources/"
cp Resources/models/kokoro/onnx/model.onnx Resources/models/kokoro/tokenizer.json Resources/models/kokoro/LICENSE.txt Resources/models/kokoro/NOTICE.txt "$bundle/Resources/Kokoro/"
ditto Resources/voices "$bundle/Resources/Kokoro/voices"
ditto "$model/espeak-ng-data" "$bundle/Resources/Kokoro/espeak-ng-data"
ditto Notices "$bundle/Resources/Notices"
lipo "$pkg/lib/libonnxruntime.1.17.1.dylib" -thin arm64 -output "$bundle/Frameworks/libonnxruntime.1.17.1.dylib"
codesign -f -s - "$bundle/Frameworks/libonnxruntime.1.17.1.dylib"
xcrun clang -arch arm64 -mmacosx-version-min=13.0 -O2 -I "$fp32" -I "$fp32/espeak-ng-1.52.0/src/include" \
    -c SpeechHelper/Native/KokoroBridge.c -o "$stage/KokoroBridge.o"
xcrun swiftc -swift-version 5 -target arm64-apple-macos13 -O SpeechHelper/*.swift \
    -import-objc-header SpeechHelper/Native/KokoroBridge.h "$stage/KokoroBridge.o" \
    "$fp32/espeak-build/src/libespeak-ng/libespeak-ng.a" "$fp32/espeak-build/src/ucd-tools/libucd.a" \
    "$pkg/lib/libonnxruntime.1.17.1.dylib" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' -o "$bundle/MacOS/MarginSpeech"
codesign -f -s - "$bundle/MacOS/MarginSpeech"
xcrun swiftc -swift-version 5 -target arm64-apple-macos13 -O -emit-library Legacy/Importer.swift Sources/AssetServer.swift Sources/Store.swift -o "$bundle/PlugIns/LegacyImporter.dylib"
codesign -f -s - "$bundle/PlugIns/LegacyImporter.dylib"
xcrun swiftc -swift-version 5 -target arm64-apple-macos13 -O Sources/main.swift Sources/AppDelegate.swift Sources/Views.swift Sources/Reader.swift Sources/Speech.swift Sources/Store.swift Sources/Ollama.swift Sources/PartialResult.swift -o "$bundle/MacOS/Margin"
codesign -f -s - "$stage/Margin.app"
codesign --verify --deep --strict "$stage/Margin.app"
if [ -e "$target" ]; then mv "$target" "$stage/previous.app"; fi
if ! mv "$stage/Margin.app" "$target"; then
    if [ -d "$stage/previous.app" ]; then mv "$stage/previous.app" "$target"; fi
    exit 1
fi
echo "$target"
