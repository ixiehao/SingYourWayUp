#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/legacy-environment.sh

version=1.5.0
architecture=$(uname -m)
if [[ "$architecture" != arm64 ]]; then
    echo "Use SINGYOURWAYUP_BUILD_NCMDUMP to supply a ncmdump executable on $architecture." >&2
    exit 1
fi
hash=3d059dcf53f4dbacd9442b443d23152e69b28ddba318e3435e2ddb282c040e2c
name="ncmdump-$version-darwin-arm64.tar.gz"
output="$PWD/.build/ncmdump"
mkdir -p "$output"
staging=$(mktemp -d "$output/prepare.XXXXXX")
trap 'rm -rf "$staging"' EXIT
curl -fsSL --retry 2 --connect-timeout 10 --max-time 90 "https://github.com/taurusxin/ncmdump/releases/download/$version/$name" -o "$staging/$name"
printf '%s  %s\n' "$hash" "$staging/$name" | shasum -a 256 -c -
tar -xOzf "$staging/$name" ncmdump > "$staging/ncmdump"
install -m 755 "$staging/ncmdump" "$output/ncmdump"
