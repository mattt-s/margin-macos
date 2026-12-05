#!/bin/sh
set -eu
cd "$1"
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
