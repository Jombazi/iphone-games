#!/usr/bin/env bash
set -euo pipefail
sdk=$1; target=$2; output=$3
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/peel-webp.XXXXXX")
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 --max-time 60 https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz -o "$work/source.tgz"
(cd "$work" && printf '%s\n' 'e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564  source.tgz' | shasum -a 256 -c)
tar -xzf "$work/source.tgz" -C "$work"
source="$work/libwebp-1.6.0"
# Compile the upstream generic C encoder for both device and simulator. No host libraries.
objects=()
for f in "$source"/sharpyuv/*.c "$source"/src/{enc,dec,dsp,utils,mux}/*.c "$here/webp.c"; do
    o="$work/$(basename "$(dirname "$f")")_$(basename "$f").o"
    xcrun clang -isysroot "$sdk" -target "$target" -O2 -I "$source" -I "$source/src" -c "$f" -o "$o"
    objects+=("$o")
done
xcrun libtool -static -o "$output" "${objects[@]}"
