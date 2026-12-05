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
cp "$model"/model.int8.onnx "$model"/voices.bin "$model"/tokens.txt "$model"/lexicon-*-en.txt "$model"/LICENSE "$bundle/Resources/Kokoro/"
ditto "$model/espeak-ng-data" "$bundle/Resources/Kokoro/espeak-ng-data"
ditto Notices "$bundle/Resources/Notices"
for name in libsherpa-onnx-c-api.dylib libonnxruntime.1.17.1.dylib; do
    lipo "$pkg/lib/$name" -thin arm64 -output "$bundle/Frameworks/$name"
    codesign -f -s - "$bundle/Frameworks/$name"
done
ln -s libonnxruntime.1.17.1.dylib "$bundle/Frameworks/libonnxruntime.dylib"
xcrun swiftc -swift-version 5 -target arm64-apple-macos13 -O SpeechHelper/*.swift -import-objc-header "$pkg/include/sherpa-onnx/c-api/c-api.h" -L "$pkg/lib" -lsherpa-onnx-c-api -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' -o "$bundle/MacOS/MarginSpeech"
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
