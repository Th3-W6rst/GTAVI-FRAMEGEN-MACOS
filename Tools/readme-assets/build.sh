#!/bin/zsh
# Regenerates every image in docs/assets from the repository: the real recordings in Tests/data and a fresh run of
# Tools/interpolation-demo. The Python environment lives in $TMPDIR, never in the repo.
#
#   Tools/readme-assets/build.sh
#
# Writes docs/assets/{hero-30-vs-60.gif, generated-frame.png, cadence.png, pipeline.svg, latency.svg}.
# Requires macOS 26 or later on Apple Silicon (for the demo), python3 and ffmpeg.
set -euo pipefail
here="${0:A:h}"
assets="${here:h:h}/docs/assets"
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

echo "Rendering the interpolation demo (121 source frames, 241 output frames)..."
"$here/../interpolation-demo/run.sh" --out "$scratch/demo" --frames 121

echo "Hero GIF..."
"$python" "$here/hero_bg.py" "$scratch/hero_bg.png"
"$here/hero.sh" "$scratch/demo" "$scratch/hero_bg.png" 150 192 5 "$assets/hero-30-vs-60.gif"

echo "Charts and diagrams..."
"$python" "$here/still.py" "$scratch/demo"
"$python" "$here/cadence.py"
"$python" "$here/pipeline.py"
"$python" "$here/latency.py"

echo "Done:"
ls -l "$assets" | awk 'NR > 1 { printf "  %8d  %s\n", $5, $9 }'
