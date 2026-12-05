#!/bin/sh
# Standalone Atmos passthrough probe. Building it does not start playback.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
out=${1:-"$root/.metal-cache/atmos-probe/atmos_probe"}
ff="$root/third_party/ffmpeg"
mkdir -p "$(dirname -- "$out")"
clang++ -std=c++17 -O2 -Wall -fobjc-arc -I"$ff/include" \
    "$root/media/atmos_probe.mm" "$root/media/media.cpp" -o "$out" \
    "$ff/lib/libavformat.a" "$ff/lib/libavcodec.a" "$ff/lib/libswscale.a" \
    "$ff/lib/libswresample.a" "$ff/lib/libavutil.a" -lz \
    -framework AVFoundation -framework CoreMedia -framework Foundation \
    -framework AudioToolbox -framework CoreAudio -framework CoreFoundation
