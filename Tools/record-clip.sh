#!/bin/zsh
# Records the capture card to a near-lossless video file, for Tools/interpolation-demo --input and
# Tools/readme-assets/build.sh --clip.
#
#   Tools/record-clip.sh                     # 30 s into ./clip.mov
#   Tools/record-clip.sh 10 /tmp/drive.mov   # 10 s into /tmp/drive.mov
#   CAPTURE_DEVICE="Capture screen 0" Tools/record-clip.sh 3 /tmp/screen.mov   # Any other video device
#
# The card is found by name ("USB3 Video", the MacroSilicon MS2131) and recorded at 1920x1080, 60 fps, in its
# native yuyv422 format, video only. Frames are kept exactly as the card delivers them (no frame rate
# conversion), so the duplicates of a 30 fps game and the card's own repeats and skips stay in the file.
#
# Encoder: ProRes 422 LT on the Mac's hardware ProRes engine (prores_videotoolbox). Measured on a MacBook Air
# M4 with a noisy 1080p60 source: 12x real time, about 24 MB/s (a 30 s clip is about 0.7 GB). Being
# intra-only, it keeps the card's noise in every frame, which the cadence classifier relies on to tell
# duplicates from new frames. libx264 ultrafast at CRF 8 also keeps up (4.5x) but writes 4x more data, and
# software ProRes (prores_ks) does not keep up (0.47x).
#
# Requires ffmpeg (Homebrew) and camera access for the terminal app (the card appears as a camera; screen
# devices need screen recording access instead).
set -euo pipefail

seconds="${1:-30}"
out="${2:-clip.mov}"
device_name="${CAPTURE_DEVICE:-USB3 Video}"
ffmpeg="${FFMPEG:-/opt/homebrew/bin/ffmpeg}"
ffprobe="${ffmpeg:h}/ffprobe"

if [[ ! -x "$ffmpeg" ]]; then
    echo "Error: ffmpeg was not found at $ffmpeg. Install it with 'brew install ffmpeg' or set FFMPEG." >&2
    exit 1
fi
if [[ ! "$seconds" =~ '^[0-9]+([.][0-9]+)?$' ]]; then
    echo "Error: the duration must be a number of seconds, got '$seconds'." >&2
    exit 2
fi

# Lists the video devices ("[index] name" lines between the video and the audio headers) and finds the index.
devices="$("$ffmpeg" -hide_banner -f avfoundation -list_devices true -i "" 2>&1 || true)"
video_devices="$(print -r -- "$devices" | sed -n '/AVFoundation video devices/,/AVFoundation audio devices/p' \
    | sed -nE 's/^\[AVFoundation[^]]*\] \[([0-9]+)\] (.*)$/\1	\2/p')"
index="$(print -r -- "$video_devices" | awk -F '\t' -v name="$device_name" '$2 == name { print $1; exit }')"
if [[ -z "$index" ]]; then
    echo "Error: no video device named \"$device_name\" was found." >&2
    echo "Connect the capture card to a USB 3 port (or set CAPTURE_DEVICE to another device). Video devices seen:" >&2
    print -r -- "$video_devices" | sed 's/^/  /' >&2
    exit 1
fi

# Screens deliver their native size; a capture card is asked for 1920x1080 directly.
input_size=(-video_size 1920x1080)
scale=()
if [[ "$device_name" == Capture\ screen* ]]; then
    input_size=()
    scale=(-vf "scale=1920:1080")
fi

echo "Recording $seconds s from \"$device_name\" (device $index) at 1920x1080, 60 fps into $out..."
log="$(mktemp "${TMPDIR:-/tmp}/record-clip.XXXXXX")"
trap 'rm -f "$log"' EXIT
# A pixel format the device does not offer makes ffmpeg fall back to one it does, with a warning in the log.
if ! "$ffmpeg" -hide_banner -nostdin -loglevel warning -y \
        -f avfoundation -framerate 60 "${input_size[@]}" -pixel_format yuyv422 -i "$index:none" \
        -t "$seconds" "${scale[@]}" -fps_mode passthrough -video_track_timescale 60000 \
        -c:v prores_videotoolbox -profile:v 1 -an "$out" 2> "$log"; then
    cat "$log" >&2
    echo "Error: recording failed. If the log mentions permission, allow camera access (or screen recording" >&2
    echo "access for a screen) for this terminal in System Settings > Privacy & Security." >&2
    exit 1
fi
grep -i -E "not supported|overriding|blocking|too full|drop" "$log" | sed 's/^/ffmpeg: /' || true

# Checks the result: frames written against the frames expected at 60 fps.
read -r frames duration <<< "$("$ffprobe" -v error -count_frames -select_streams v:0 \
    -show_entries stream=nb_read_frames:format=duration -of default=noprint_wrappers=1:nokey=1 "$out" | paste -sd ' ' -)"
expected="$(printf '%.0f' "$(( seconds * 60 ))")"
size_mb="$(( $(stat -f %z "$out") / 1000000 ))"
printf 'Wrote %s: %d frames in %.2f s (%.2f fps; %d expected at 60 fps), %d MB.\n' \
    "$out" "$frames" "$duration" "$(( frames / duration ))" "$expected" "$size_mb"
if (( frames < expected * 0.98 )); then
    echo "Warning: more than 2% of the frames are missing. The device may not deliver 60 fps in this mode," >&2
    echo "or a static screen sent fewer frames; check the log above." >&2
fi
