#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=${MARGIN_BENCH_DIR:-$(mktemp -d)}
mkdir -p "$work"
cd "$work"
work=$(pwd)
echo "Benchmark files: $work"
pkg=sherpa-onnx-v1.12.20-osx-universal2-shared
model=kokoro-int8-multi-lang-v1_0
fetch() (
    name=$1
    if [ ! -f "$name" ]; then
        tmp=$(mktemp "./$name.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        curl --fail --location --retry 2 "$2" -o "$tmp"
        printf '%s  %s\n' "$3" "$tmp" | shasum -a 256 -c -
        mv "$tmp" "$name"
    fi
    printf '%s  %s\n' "$3" "$name" | shasum -a 256 -c -
    tar -xjf "$name"
)
base=https://github.com/k2-fsa/sherpa-onnx/releases/download
fetch runtime-v1.tar.bz2 "$base/v1.12.20/$pkg.tar.bz2" ee78b87028e42e461cd828ce4a4fdcaed602b659a811cd104c4219aecf0a0290
fetch model.tar.bz2 "$base/tts-models/$model.tar.bz2" 72c347230107ef8a31098ec4d468a605244beef5f1ed00db97efa13518800653
sh "$root/scripts/prepare-models.sh"
swiftc -swift-version 5 -O -target arm64-apple-macos13 "$here/Native/main.swift" "$root/SpeechHelper/Currency.swift" \
    -import-objc-header "$pkg/include/sherpa-onnx/c-api/c-api.h" \
    -L "$pkg/lib" -lsherpa-onnx-c-api -Xlinker -rpath -Xlinker "$work/$pkg/lib" -o native-benchmark
swiftc -O "$here/Web/main.swift" "$root/Sources/AssetServer.swift" -o web-benchmark
for trial in 1 2 3; do
    for text in 'Margin' 'Please turn off the lights when you leave.' 'These symbols denote the start of the next chapter. When you read a new sentence, pause for a moment and listen to how each word sounds before you continue.'; do
        printf '\nTrial %s: %s\n' "$trial" "$text"
        ./web-benchmark "$root/Resources" "$text"
        ./native-benchmark "$model" af_heart 1 "$text" result.wav
    done
done
