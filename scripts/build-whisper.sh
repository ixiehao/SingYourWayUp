#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.build/whisper"
version="1.9.6"
archive="$root/whisper-$version.tar.gz"
sha256="7ab15dc88022d2425ad94dcffd8abbf1b6d7018089b4e48d6b40780738e0b445"
cmake="${CMAKE:-cmake}"
mkdir -p "$root/source"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 2 --output "$archive.part" \
        "https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/refs/tags/v$version"
    mv "$archive.part" "$archive"
fi
printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 -c -
tar -xf "$archive" -C "$root/source" --strip-components=1
MACOSX_DEPLOYMENT_TARGET=14.0 "$cmake" -S "$root/source" -B "$root/build" \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release -DWHISPER_BUILD_TESTS=OFF \
    -DWHISPER_BUILD_SERVER=OFF -DGGML_METAL_EMBED_LIBRARY=ON
"$cmake" --build "$root/build" --target whisper-cli -j 6
