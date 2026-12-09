#!/bin/zsh
# Regenerates every image in docs/assets from the repository: the real recordings in Tests/data and a fresh run of
# Tools/interpolation-demo, on the synthetic scene or on a real clip. The Python environment lives in $TMPDIR,
# never in the repo.
#
#   Tools/readme-assets/build.sh                                  # Synthetic scene
#   Tools/readme-assets/build.sh --clip clip.mov --start 12       # Real footage: a Tools/record-clip.sh recording
#                                                                 # or a downloaded 30 fps video
#
#   --clip FILE       Builds the hero GIF, the generated-frame still and metalfx.png from this clip (a 60 fps
#                     capture card recording or a 30 fps video)
#   --start S         Where the footage starts in the clip, in seconds (default: 0)
#   --frame N         Output frame (output60 number) of the generated frame in the still (default: picked by motion)
#   --zoom X,Y,W,H    Zoom region of the still, in 1920x1080 pixels (default: where the real frames differ most)
#   --caption TEXT    What the footage is, for the captions (default: real gameplay through the capture card for a
#                     60 fps clip, a 30 fps video otherwise)
#   --no-timing       Leaves the measured interpolation time out of the captions (use it when the Mac was busy:
#                     other load inflates the time, and the caption would mislead)
#   --metalfx-at S    Clip time, in seconds, of the frame shown in metalfx.png (default: --start)
#   --metalfx-zoom X,Y  Top-left of the metalfx.png zoom, in 1920x1080 pixels (default: where MetalFX changes most)
#   --out DIR         Where to write the images (default: docs/assets)
#
# Writes hero-30-vs-60.gif, generated-frame.png (generated-frame-synthetic.png for the synthetic scene), cadence.svg,
# pipeline.svg, latency.svg, and with --clip also metalfx.png (one frame of the clip at 3840x2160, stretched and
# through MetalFX) and social-preview.png (the 1280x640 card for the repository's Settings → Social preview).
# The animations are kept under 9.5 MB, which GitHub renders comfortably: when one comes out
# larger, it is rebuilt with fewer colours or a lower quality, then fewer frames or a smaller width.
# Requires macOS 26 or later on Apple Silicon (for the demo), python3 and ffmpeg.
set -euo pipefail
here="${0:A:h}"
assets="${here:h:h}/docs/assets"
clip="" start=0 still_options=()
metalfx_at="" metalfx_options=()
while (( $# )); do
    case "$1" in
        --clip) clip="${2:A}"; shift ;;
        --start) start="$2"; shift ;;
        --frame) still_options+=(--frame "$2"); shift ;;
        --zoom) still_options+=(--zoom "$2"); shift ;;
        --caption) export README_SOURCE_CAPTION="$2"; shift ;;
        --no-timing) export README_NO_TIMING=1 ;;
        --metalfx-at) metalfx_at="$2"; shift ;;
        --metalfx-zoom) metalfx_options+=(--zoom "$2"); shift ;;
        --out) assets="${2:A}"; shift ;;
        -h|--help) sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown argument: $1. Use --help." >&2; exit 2 ;;
    esac
    shift
done
if [[ -z "$clip" ]] && [[ -n "$metalfx_at" || ${#metalfx_options[@]} -gt 0 ]]; then
    echo "--metalfx-at and --metalfx-zoom need --clip: metalfx.png is only built from a clip." >&2; exit 2
fi
export README_ASSETS_DIR="$assets"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/readme-assets.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

venv="${TMPDIR:-/tmp}/framegen-readme-assets-venv"
if [[ ! -x "$venv/bin/python" ]]; then
    python3 -m venv "$venv"
fi
"$venv/bin/pip" install --quiet --disable-pip-version-check -r "$here/requirements.txt"
export PYTHONDONTWRITEBYTECODE=1
python="$venv/bin/python"
mkdir -p "$assets"

if [[ -n "$clip" ]]; then
    # 4.5 s covers the hero (2.5 s of footage at half speed) with room for the still's frame pick.
    echo "Running the interpolation demo on $clip from $start s..."
    "$here/../interpolation-demo/run.sh" --input "$clip" --start "$start" --duration 4.5 --out "$scratch/demo"
else
    echo "Rendering the interpolation demo (121 source frames, 241 output frames)..."
    "$here/../interpolation-demo/run.sh" --out "$scratch/demo" --frames 121
fi

echo "Hero GIF..."
"$python" "$here/hero_bg.py" "$scratch/hero_bg.png" "$scratch/demo"
hero="$assets/hero-30-vs-60.gif"
# Settings, from best to smallest: frames (30 per second of GIF, at half speed), colours, Bayer dither scale.
for setting in "150 192 5" "150 128 4" "150 96 4" "150 64 3" "120 64 3" "90 64 3" "90 48 2"; do
    "$here/hero.sh" "$scratch/demo" "$scratch/hero_bg.png" ${=setting} "$hero"
    size=$(stat -f %z "$hero")
    printf '  %s with [%s]: %.1f MB\n' "${hero:t}" "$setting" "$(( size / 1e6 ))"
    (( size <= 9500000 )) && break
done
(( size <= 9500000 )) || echo "Warning: ${hero:t} is still above 9.5 MB with the last setting." >&2

if [[ -n "$clip" ]]; then
    # MetalFX: one frame of the clip drawn at 3840x2160 by Tools/upscale-demo, with the app's shaders and scaler.
    echo "MetalFX comparison..."
    ffmpeg -loglevel error -y -ss "${metalfx_at:-$start}" -i "$clip" -frames:v 1 \
        -vf "scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2" "$scratch/metalfx-frame.png"
    "$here/../upscale-demo/run.sh" --out "$scratch/upscale" "$scratch/metalfx-frame.png"
    "$python" "$here/metalfx.py" "$scratch/upscale" --footage "$scratch/demo" "${metalfx_options[@]}"
    echo "Social preview..."
    "$python" "$here/social.py" "$clip" --at "${metalfx_at:-$start}"
fi

echo "Charts and diagrams..."
"$python" "$here/still.py" "$scratch/demo" "${still_options[@]}"
"$python" "$here/cadence.py"
"$python" "$here/pipeline.py"
"$python" "$here/latency.py"

echo "Done:"
ls -l "$assets" | awk 'NR > 1 { printf "  %8d  %s\n", $5, $9 }'
