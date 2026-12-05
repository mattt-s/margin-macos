#!/bin/sh
set -eu
cd "$1"
fetch() (
    file=$1
    url=$2
    hash=$3
    check() { printf '%s  %s\n' "$hash" "$1" | shasum -a 256 -c -; }
    if [ ! -f "$file" ]; then
        temp=$(mktemp "./$file.XXXXXX")
        trap 'rm -f "$temp"' EXIT
        curl --fail --location --retry 2 --output "$temp" "$url"
        check "$temp"
        mv "$temp" "$file"
    else
        check "$file"
    fi
)
fetch onnxruntime_c_api.h https://cdn.jsdelivr.net/gh/microsoft/onnxruntime@v1.17.1/include/onnxruntime/core/session/onnxruntime_c_api.h 7e47eb78563da119f740dc0ddfda96800e779e0bcbd169a9a49e9c10746c4cd5
fetch espeak.tar.gz https://codeload.github.com/espeak-ng/espeak-ng/tar.gz/refs/tags/1.52.0 bb4338102ff3b49a81423da8a1a158b420124b055b60fa76cfb4b18677130a23
tar -xzf espeak.tar.gz
cmake -S espeak-ng-1.52.0 -B espeak-build \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
    -DUSE_ASYNC=OFF -DUSE_MBROLA=OFF -DUSE_SPEECHPLAYER=OFF -DUSE_LIBPCAUDIO=OFF -DUSE_LIBSONIC=OFF \
    -DBUILD_SHARED_LIBS=OFF
cmake --build espeak-build --target espeak-ng --parallel 6
