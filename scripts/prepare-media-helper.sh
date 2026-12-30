#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

tag=n8.0.4
hash=6fd5700bee71496b796d6307b0bea69ce9886104d8e7fd6a7ba0717884ca6524
output="$PWD/.build/media-codec"
archive="$output/ffmpeg-$tag.tar.gz"
mkdir -p "$output"
staging=$(mktemp -d "$output/prepare.XXXXXX")
trap 'rm -rf "$staging"' EXIT
if [[ ! -f "$archive" ]]; then
    curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 \
        "https://codeload.github.com/FFmpeg/FFmpeg/tar.gz/refs/tags/$tag" -o "$staging/source.tar.gz"
    printf '%s  %s\n' "$hash" "$staging/source.tar.gz" | shasum -a 256 -c -
    mv "$staging/source.tar.gz" "$archive"
fi
printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
tar -xzf "$archive" -C "$staging"
cd "$staging/FFmpeg-$tag"
./configure --disable-autodetect --disable-network --disable-everything --disable-doc \
    --disable-ffplay --disable-ffprobe --disable-avdevice --enable-small \
    --enable-protocol=file --enable-demuxer=asf,ape,wav \
    --enable-decoder=wmav1,wmav2,wmapro,wmalossless,wmavoice,ape,pcm_s16le \
    --enable-encoder=flac,pcm_s16le --enable-muxer=flac,wav --enable-filter=aresample,aformat,anull,atrim,atempo \
    --extra-cflags=-mmacosx-version-min=14.0 --extra-ldflags=-mmacosx-version-min=14.0
jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '4')
make -j "$jobs" ffmpeg
install -m 755 ffmpeg "$output/ffmpeg"
