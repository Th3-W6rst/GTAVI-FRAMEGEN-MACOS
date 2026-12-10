#!/bin/zsh
# Builds and runs interpolation-demo, compiled together with the app's own Cadence, FrameAnalysis,
# FrameInterpolator and Reserve sources, and writes the frames as PNG.
#
#   Tools/interpolation-demo/run.sh                      # Synthetic scene: 90 frames into ./interpolation-demo-output
#   Tools/interpolation-demo/run.sh --out /tmp/demo --frames 60 --speed 1.5
#   Tools/interpolation-demo/run.sh --input clip.mov --start 12 --duration 5 --video
#                                                        # A capture card recording (60 fps) or a 30 fps video
#   --video                                              # Also encodes side-by-side.mp4 with ffmpeg
#   Tools/interpolation-demo/run.sh --build-only         # Only compiles (CI checks the app sources still fit)
#
# Requires macOS 26 or later on Apple Silicon.
set -euo pipefail
here="${0:A:h}"
sources="${here:h:h}/Sources"
binary="${TMPDIR:-/tmp}/interpolation-demo"
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 "$here"/*.swift \
    "$sources/BorderRepair.swift" "$sources/Cadence.swift" "$sources/FrameAnalysis.swift" "$sources/FrameInterpolator.swift" "$sources/Reserve.swift" \
    -o "$binary"
[[ "${1:-}" == "--build-only" ]] && exit 0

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
    # Left: the input in real time (each game frame held as long as it was on the input). Right: the 60 fps result.
    ffmpeg -loglevel error -y -f concat -safe 0 -i "$out/source30.ffconcat" -framerate 60 -i "$out/output60/%04d.png" \
        -filter_complex "[0]fps=60,scale=960:-2[a];[1]scale=960:-2[b];[a][b]hstack=shortest=1" \
        -c:v libx264 -pix_fmt yuv420p -crf 18 "$out/side-by-side.mp4"
    echo "Wrote $out/side-by-side.mp4"
fi
