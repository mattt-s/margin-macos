#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
work=${MARGIN_FP32_WORK:-$(mktemp -d)}
mkdir -p "$work"
work=$(cd "$work" && pwd)
deps=${MARGIN_NATIVE_DEPS:-"$work/dependencies"}
mkdir -p "$deps"
deps=$(cd "$deps" && pwd)
lib="$deps/sherpa-onnx-v1.12.20-osx-universal2-shared/lib"
if [ ! -f "$lib/libonnxruntime.1.17.1.dylib" ]; then
    sh "$root/scripts/prepare-native.sh" "$deps"
fi
sh "$root/scripts/prepare-models.sh"
header="$work/onnxruntime_c_api.h"
if [ ! -f "$header" ]; then
    curl --fail --location --retry 2 --output "$header" \
        https://cdn.jsdelivr.net/gh/microsoft/onnxruntime@v1.17.1/include/onnxruntime/core/session/onnxruntime_c_api.h
fi
printf '%s  %s\n' 7e47eb78563da119f740dc0ddfda96800e779e0bcbd169a9a49e9c10746c4cd5 "$header" | shasum -a 256 -c -
xcrun clang -arch arm64 -mmacosx-version-min=13.0 -O2 -I "$work" -c "$here/Probe.c" -o "$work/Probe.o"
xcrun swiftc -parse-as-library -target arm64-apple-macos13 -O -import-objc-header "$here/Probe.h" \
    "$here/Native.swift" "$work/Probe.o" "$lib/libonnxruntime.1.17.1.dylib" \
    -Xlinker -rpath -Xlinker "$lib" -o "$work/native-fp32"
"$work/native-fp32" "$root/Resources/models/kokoro/onnx/model.onnx" "$here/inputs.json" \
    "$root/Resources/voices/af_heart.bin" "$work/agreement.f32"
ffmpeg -v error -y -f f32le -ar 24000 -ac 1 -i "$work/agreement.f32" -c:a pcm_s16le "$work/Native-FP32-agreement.wav"
echo "$work/Native-FP32-agreement.wav"
