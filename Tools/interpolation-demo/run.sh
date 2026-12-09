#!/bin/zsh
# Builds and runs interpolation-demo: renders a synthetic 30 fps scene, doubles it to 60 fps with
# VTLowLatencyFrameInterpolation and writes the frames as PNG. No capture card needed.
#
#   Tools/interpolation-demo/run.sh                      # 90 frames into ./interpolation-demo-output
#   Tools/interpolation-demo/run.sh --out /tmp/demo --frames 60 --speed 1.5
#   Tools/interpolation-demo/run.sh --video             # also encode side-by-side.mp4 with ffmpeg
#
# Requires macOS 26 or later on Apple Silicon.
set -euo pipefail
here="${0:A:h}"
binary="${TMPDIR:-/tmp}/interpolation-demo"
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 "$here/main.swift" -o "$binary"

video=false
arguments=()
out="interpolation-demo-output"
while (( $# )); do
    case "$1" in
        --video) video=true ;;
        --out) out="$2"; arguments+=("$1" "$2"); shift ;;
        *) arguments+=("$1") ;;
    esac
    shift
done
"$binary" --out "$out" "${arguments[@]}"

if $video; then
    # Left: the 30 fps source (each frame shown twice). Right: the 60 fps result. Both play in real time.
    ffmpeg -loglevel error -y -framerate 30 -i "$out/source30/%04d.png" -framerate 60 -i "$out/output60/%04d.png" \
        -filter_complex "[0]fps=60,scale=960:-2[a];[1]scale=960:-2[b];[a][b]hstack" \
        -c:v libx264 -pix_fmt yuv420p -crf 18 "$out/side-by-side.mp4"
    echo "Wrote $out/side-by-side.mp4"
fi
