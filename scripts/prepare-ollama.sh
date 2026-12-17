#!/bin/sh
set -eu
version=0.40.15
archive="$1/ollama-$version.tgz"
sha=607c79d5d6315ef9d896db83adde736a4c0057196329843544e79b95afb260a8
if [ ! -f "$archive" ]; then
  tmp=$(mktemp "$archive.XXXXXX")
  trap 'rm -f "$tmp"' EXIT
  curl -fL --retry 2 "https://github.com/ollama/ollama/releases/download/v$version/ollama-darwin.tgz" -o "$tmp"
  printf '%s  %s\n' "$sha" "$tmp" | shasum -a 256 -c -
  mv "$tmp" "$archive"
fi
printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c -
engine="$2/Resources/Engine"
mkdir -p "$engine"
# Root GGML libraries in this distribution are Intel-only. ARM llama-server is self-contained.
tar -xzf "$archive" -C "$engine" ollama llama-server mlx_metal_v3 mlx_metal_v4 '*LICENSE*' '*NOTICE*'
for binary in "$engine/ollama" "$engine/llama-server" "$engine"/mlx_metal_*/*.dylib; do
  lipo -verify_arch arm64 "$binary"
  codesign --force --sign - "$binary"
  codesign --verify --strict "$binary"
done
