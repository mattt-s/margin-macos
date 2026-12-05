#!/bin/sh
set -eu
cd "$(dirname "$0")/../Resources/models/kokoro"
mkdir -p onnx
prepare() (
    file="onnx/$1"
    digest=$2
    check() {
        printf '%s  %s\n' "$digest" "$1" | shasum -a 256 -c -
    }
    if [ -f "$file" ]; then
        check "$file"
        exit
    fi
    tmp=$(mktemp "$file.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    curl --fail --location --retry 2 --output "$tmp" "https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX/resolve/4685882/$file"
    check "$tmp"
    mv "$tmp" "$file"
)
prepare model.onnx 8fbea51ea711f2af382e88c833d9e288c6dc82ce5e98421ea61c058ce21a34cb
if [ "${1:-}" != fp32 ]; then
    prepare model_quantized.onnx fbae9257e1e05ffc727e951ef9b9c98418e6d79f1c9b6b13bd59f5c9028a1478
fi
