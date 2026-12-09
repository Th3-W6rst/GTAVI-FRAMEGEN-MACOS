#!/bin/bash
# Builds the hero GIF: the 30 fps input on the left, the 60 fps output on the right, both at half speed.
# The input plays from source30.ffconcat, so each game frame stays as long as it did on the input. The palette
# counts every pixel (stats_mode=full): with only the changing ones, real footage takes the colours of the labels.
# Usage: hero.sh DEMO_DIR BACKGROUND_PNG FRAMES COLORS BAYER_SCALE OUT_GIF
set -euo pipefail
demo="$1"; background="$2"; frames="$3"; colors="$4"; bayer="$5"; out="$6"
ffmpeg -loglevel error -y -loop 1 -framerate 30 -i "$background" \
    -f concat -safe 0 -i "$demo/source30.ffconcat" \
    -framerate 30 -start_number 0 -i "$demo/output60/%04d.png" -filter_complex "
[1]setpts=2*PTS,fps=30,scale=476:268:flags=lanczos[l];[2]scale=476:268:flags=lanczos[r];
[0][l]overlay=16:62:shortest=1[a];[a][r]overlay=508:62:shortest=1,trim=end_frame=$frames,split[x][y];
[x]palettegen=max_colors=$colors:stats_mode=full[p];[y][p]paletteuse=dither=bayer:bayer_scale=$bayer:diff_mode=rectangle" -loop 0 "$out"
