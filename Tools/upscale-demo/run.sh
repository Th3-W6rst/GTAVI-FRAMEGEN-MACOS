#!/bin/zsh
# Builds and runs upscale-demo: a 1920x1080 PNG drawn at 3840x2160 the way the app draws it, with MetalFX
# (upscaling on, key R) and stretched (upscaling off), plus the MetalFX GPU time per frame. The shaders come from
# Sources/Renderer.swift at run time, so the demo follows the app.
#
#   Tools/upscale-demo/run.sh --out /tmp/upscale frame.png [more.png ...]
#   Tools/upscale-demo/run.sh --out /tmp/upscale --iterations 300 frame.png
#   Tools/upscale-demo/run.sh --build-only               # Only compiles
#
# A frame from a video: ffmpeg -ss 2.2 -i clip.mp4 -frames:v 1 frame.png
# Writes NAME-metalfx.png, NAME-stretched.png and timing.json in the output directory. Run with --help for options.
# Requires macOS 26 or later on Apple Silicon.
set -euo pipefail
here="${0:A:h}"
binary="${TMPDIR:-/tmp}/upscale-demo"
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 "$here/main.swift" -o "$binary"
[[ "${1:-}" == "--build-only" ]] && exit 0
"$binary" --renderer "${here:h:h}/Sources/Renderer.swift" "$@"
