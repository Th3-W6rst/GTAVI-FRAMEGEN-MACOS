"""Draws metalfx.png: one 1080p frame on a 4K display, stretched (upscaling off) next to MetalFX (upscaling on).

Usage: metalfx.py UPSCALE_DIR [--name NAME] [--zoom X,Y] [--footage DEMO_DIR]
  UPSCALE_DIR holds NAME-metalfx.png, NAME-stretched.png and timing.json from Tools/upscale-demo/run.sh.
  --name     Which frame of that run (default: the first one).
  --zoom     Top-left corner of the zoomed region, in 1920x1080 pixels (default: where the two outputs differ most).
  --footage  The interpolation demo's directory, so the caption describes the clip as the other images do.

The full frame is shown small with the region marked; below it, that region of both 3840x2160 outputs at 2:1 (each
output pixel drawn as 2 x 2, no smoothing). The MetalFX GPU time comes from timing.json and is left out with
build.sh --no-timing (README_NO_TIMING); when the Mac was busy while measuring (other apps on the GPU, or a CPU load
average above the core count), the caption says so.
"""
import argparse
import json
import os
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw
import footage
from paths import ASSETS
from theme import *

parser = argparse.ArgumentParser()
parser.add_argument("upscale")
parser.add_argument("--name")
parser.add_argument("--zoom")
parser.add_argument("--footage")
args = parser.parse_args()
UPSCALE = Path(args.upscale)
report = json.loads((UPSCALE / "timing.json").read_text())
frame = next((f for f in report["frames"] if Path(f["input"]).stem == args.name), None) if args.name else report["frames"][0]
if frame is None:
    raise SystemExit("No frame named %s in %s." % (args.name, UPSCALE / "timing.json"))
upscaled = Image.open(UPSCALE / frame["metalfx_png"]).convert("RGB")
stretched = Image.open(UPSCALE / frame["stretched_png"]).convert("RGB")
in_w, in_h = (int(v) for v in frame["input_size"].split("x"))
out_w, out_h = upscaled.size
FACTOR = out_w / in_w  # Output pixels per input pixel (2 for 1080p on 4K).

W, M, GAP = 1960, 40, 24
PW = (W - 2 * M - GAP) // 2  # Each zoom panel: 928 x 800 screen pixels.
PH = 800
ZOOM = 2  # Screen pixels per output pixel in the panels.
REGION = (PW // ZOOM, PH // ZOOM)  # In output pixels: 464 x 400 (232 x 200 of the 1080p frame).


def pick_zoom():
    """The REGION with the largest luma difference between the two outputs (searched at 1/8 size)."""
    k = 8
    small = (out_w // k, out_h // k)
    a = np.asarray(upscaled.convert("L"), dtype=np.float64)
    b = np.asarray(stretched.convert("L"), dtype=np.float64)
    diff = np.asarray(Image.fromarray(np.abs(a - b).astype(np.float32)).resize(small, Image.BOX), dtype=np.float64)
    integral = np.pad(diff.cumsum(0).cumsum(1), ((1, 0), (1, 0)))
    w, h = REGION[0] // k, REGION[1] // k
    sums = integral[h:, w:] - integral[:-h, w:] - integral[h:, :-w] + integral[:-h, :-w]
    y, x = np.unravel_index(np.argmax(sums), sums.shape)
    return int(x) * k, int(y) * k


if args.zoom:
    zx, zy = (round(int(v) * FACTOR) for v in args.zoom.split(","))
else:
    zx, zy = pick_zoom()
zx, zy = min(max(zx, 0), out_w - REGION[0]), min(max(zy, 0), out_h - REGION[1])
CROP = (zx, zy, zx + REGION[0], zy + REGION[1])
print("Zoom: %d,%d in %s pixels (%s output pixels at %d:1)"
      % (round(zx / FACTOR), round(zy / FACTOR), frame["input_size"], "%dx%d" % REGION, ZOOM))

timing = None if os.environ.get("README_NO_TIMING") else frame["metalfx_encode"]
load, cores, gpu_busy = report["load_average_1_5_15"][0], report["cpu_cores"], report.get("gpu_busy_before_percent")
# Other apps on the GPU stretch the measured time; a heavy CPU load hints at it too. Either way the caption says so.
busy = load > cores or (gpu_busy or 0) >= 10

TW = 704
TH = round(TW * out_h / out_w)
TOP = 118
ZTOP = TOP + 44 + TH + 40
H = ZTOP + 44 + PH + 104
img = Image.new("RGB", (W, H), BG)
d = ImageDraw.Draw(img)
d.text((M, 40), "MetalFX upscaling, up close", font=font(30, "Semibold"), fill=TEXT, anchor="lm")
d.text((M, 78), "The same %s frame on a %s display: stretched by the app's conversion pass, or upscaled by MetalFX."
       % (frame["input_size"], frame["output_size"]), font=font(18), fill=MUTED, anchor="lm")
d.text((W - M, 40), footage.CREDIT, font=font(15), fill=MUTED, anchor="rm")


def header(x, y, color, title, sub):
    d.rounded_rectangle((x, y + 6, x + 12, y + 18), radius=3, fill=color)
    d.text((x + 22, y + 12), title, font=font(20, "Semibold"), fill=TEXT, anchor="lm")
    tw = d.textlength(title, font=font(20, "Semibold"))
    d.text((x + 22 + tw + 12, y + 13), sub, font=font(17), fill=MUTED, anchor="lm")


# Full frame, with the zoomed region marked.
header(M, TOP, TEXT, "Full frame", "The marked region is zoomed below")
ty = TOP + 44
img.paste(upscaled.resize((TW, TH), Image.LANCZOS), (M, ty))
d.rectangle((M - 2, ty - 2, M + TW + 1, ty + TH + 1), outline=GRID, width=2)
s = TW / out_w
d.rectangle((M + CROP[0] * s - 1, ty + CROP[1] * s - 1, M + CROP[2] * s + 1, ty + CROP[3] * s + 1), outline=TEXT, width=2)

# Key facts, beside the full frame.
fx = M + TW + 64
facts = [("Resolution", "%s → %s" % (frame["input_size"], frame["output_size"]),
          "MTLFXSpatialScaler, bgra8Unorm in and out, perceptual colour processing")]
if timing:
    facts.append(("MetalFX time on the GPU", "%.1f ms per frame" % timing["mean_ms"],
                  "p95 %.1f ms. Whole upscaled path %.1f ms, stretched path %.1f ms."
                  % (timing["p95_ms"], frame["upscaled_path"]["mean_ms"], frame["stretched_path"]["mean_ms"])))
facts.append(("When it runs", "Screen wider and taller than the video",
              "On by default; key R toggles it. Otherwise the frame gets the plain stretch on the left."))
fy = ty - 8
step = (TH + 20) // len(facts)
for label, value, note in facts:
    d.text((fx, fy + 10), label, font=font(19, "Medium"), fill=MUTED, anchor="lm")
    d.text((fx, fy + 50), value, font=font(34, "Semibold"), fill=TEXT, anchor="lm")
    d.text((fx, fy + 90), note, font=font(18), fill=MUTED, anchor="lm")
    if timing and busy and label.startswith("MetalFX"):
        d.text((fx, fy + 116), "Measured while other apps kept the Mac busy: %sload average %.0f on %d cores."
               % ("GPU %d%% busy before the run, " % gpu_busy if gpu_busy is not None else "", load, cores),
               font=font(18, "Medium"), fill=RESERVE, anchor="lm")
    fy += step

# The two zooms.
panels = [(DUPLICATE, "Stretched (MetalFX off)", "Bilinear, the conversion shader's sampler", stretched),
          (GENERATED, "MetalFX spatial upscale", "On by default", upscaled)]
for i, (color, title, sub, image) in enumerate(panels):
    x = M + i * (PW + GAP)
    header(x, ZTOP, color, title, sub)
    y = ZTOP + 44
    img.paste(image.crop(CROP).resize((PW, PH), Image.NEAREST), (x, y))
    d.rectangle((x - 2, y - 2, x + PW + 1, y + PH + 1), outline=GENERATED if i else GRID, width=2)

source = (footage.source(footage.load(args.footage)) if args.footage
          else os.environ.get("README_SOURCE_CAPTION") or "Real GTA VI footage")
lines = ["Both zooms show the same %dx%d pixels of the %s output at 2:1 (one output pixel = 2 x 2 here, no smoothing),"
         " drawn with the app's own shaders and MetalFX settings by Tools/upscale-demo." % (REGION + (frame["output_size"],))]
if timing:
    lines.append("%s. GPU time on an %s: mean of %d frames after a warm-up, one command buffer at a time."
                 % (source, report["device"], report["iterations"]))
else:
    lines.append("%s, drawn on an %s." % (source, report["device"]))
for line in lines:
    if d.textlength(line, font=font(18)) > W - 2 * M:
        raise SystemExit("Caption too long for metalfx.png (shorten --caption): " + line)
d.text((M, H - 64), lines[0], font=font(18), fill=MUTED, anchor="lm")
d.text((M, H - 34), lines[1], font=font(18), fill=MUTED, anchor="lm")
img.save(ASSETS / "metalfx.png", optimize=True)
