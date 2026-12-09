"""Draws generated-frame.png: a generated frame between the two real frames around it, each with a zoomed crop.

Usage: still.py DEMO_DIR [--frame N] [--zoom X,Y,W,H]
  DEMO_DIR holds source30/, output60/, frames.csv and stats.json from Tools/interpolation-demo/run.sh.

Synthetic scene (run with --frames 121): output frames 138 to 140 and the ARCADE sign, with its measured edges
and the PSNR against the true middle frame.
A clip (run with --input): unless given, the generated frame is the one whose motion (the app's change measure,
from input.csv) sits at the 75th percentile of the segment, and the zoom is the 800 x 600 region where its two
real neighbours differ most. --frame takes an output60 number of a generated frame; --zoom takes a region in
1920 x 1080 pixels.
"""
import argparse
import csv
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw
import footage
from paths import ASSETS
from theme import *

parser = argparse.ArgumentParser()
parser.add_argument("demo")
parser.add_argument("--frame", type=int)
parser.add_argument("--zoom")
args = parser.parse_args()
DEMO = Path(args.demo)
stats = footage.load(DEMO)
clip = footage.is_clip(stats)
rows = list(csv.DictReader(open(DEMO / "frames.csv")))
ZOOM_SIZE = (800, 600)


def load(n):
    return Image.open(DEMO / "output60" / ("%04d.png" % n)).convert("RGB")


def is_triplet(i):
    """A generated frame shown between the real frame before it and the real frame it leads to."""
    if not 0 < i < len(rows) - 1:
        return False
    before, generated, after = rows[i - 1], rows[i], rows[i + 1]
    if (before["kind"], generated["kind"], after["kind"]) != ("real", "generated", "real"):
        return False
    if not (before["source30"] and generated["source30"] and after["source30"]):
        return False
    return after["source30"] == generated["source30"] and int(before["source30"]) == int(generated["source30"]) - 1


def pick_frame():
    changes = {int(r["input_frame"]): int(r["change"]) for r in csv.DictReader(open(DEMO / "input.csv"))}
    candidates = [i for i in range(len(rows)) if is_triplet(i)]
    if not candidates:
        raise SystemExit("No generated frame sits between two real frames in this segment.")
    candidates.sort(key=lambda i: changes.get(int(rows[i + 1]["input_frame"]), 0))
    return candidates[round(0.75 * (len(candidates) - 1))]


def pick_zoom(before, after):
    """The ZOOM_SIZE window with the largest luma difference between the two real frames (searched at 1/4 size)."""
    a = np.asarray(before.convert("L").resize((480, 270), Image.BOX), dtype=np.float64)
    b = np.asarray(after.convert("L").resize((480, 270), Image.BOX), dtype=np.float64)
    diff = np.abs(a - b)
    integral = np.pad(diff.cumsum(0).cumsum(1), ((1, 0), (1, 0)))
    w, h = ZOOM_SIZE[0] // 4, ZOOM_SIZE[1] // 4
    sums = integral[h:, w:] - integral[:-h, w:] - integral[h:, :-w] + integral[:-h, :-w]
    y, x = np.unravel_index(np.argmax(sums), sums.shape)
    return (int(x) * 4, int(y) * 4, int(x) * 4 + ZOOM_SIZE[0], int(y) * 4 + ZOOM_SIZE[1])


if clip:
    middle = args.frame if args.frame is not None else pick_frame()
    if not is_triplet(middle):
        raise SystemExit("Output frame %d is not a generated frame between two real ones (see frames.csv)." % middle)
    frames = [load(n) for n in (middle - 1, middle, middle + 1)]
    if args.zoom:
        x, y, w, h = (int(v) for v in args.zoom.split(","))
        CROP = (x, y, x + w, y + h)
    else:
        CROP = pick_zoom(frames[0], frames[2])
    computed = "%.1f ms" % float(rows[middle]["generation_ms"])
    print("Generated frame: output60/%04d.png, zoom %d,%d,%d,%d" % (middle, CROP[0], CROP[1], CROP[2] - CROP[0], CROP[3] - CROP[1]))
else:
    frames = [load(n) for n in (138, 139, 140)]
    CROP = (800, 430, 1600, 1030)  # 800 x 600 region with signs and the car
    EDGES = (1045, 1031, 1015)  # Left edge of the ARCADE sign in each frame (measured from the PNGs)
    computed = footage.per_frame(stats)

PW, M, GAP = 620, 40, 24
PH = round(PW * 9 / 16)
ZH = round(PW * (CROP[3] - CROP[1]) / (CROP[2] - CROP[0]))
W = 2 * M + 3 * PW + 2 * GAP
TOP = 118
H = TOP + 44 + PH + 20 + ZH + 92
img = Image.new("RGB", (W, H), BG)
d = ImageDraw.Draw(img)
d.text((M, 40), "One generated frame, up close", font=font(30, "Semibold"), fill=TEXT, anchor="lm")
d.text((M, 78), "VTLowLatencyFrameInterpolation receives the two real frames and returns the one in between, at phase 0.5.",
       font=font(18), fill=MUTED, anchor="lm")
if clip:
    d.text((W - M, 40), footage.CREDIT, font=font(15), fill=MUTED, anchor="rm")
labels = [(REAL, "Previous real frame", "t = 0 ms"),
          (GENERATED, "Generated frame", "t = 16.7 ms" + ("  ·  computed in %s" % computed if footage.show_timing(stats) else "")),
          (REAL, "Next real frame", "t = 33.3 ms")]
s = PW / 1920
for i, (frame, (color, title, sub)) in enumerate(zip(frames, labels)):
    x = M + i * (PW + GAP)
    y = TOP + 44
    d.rounded_rectangle((x, TOP + 6, x + 12, TOP + 18), radius=3, fill=color)
    d.text((x + 22, TOP + 12), title, font=font(20, "Semibold"), fill=TEXT, anchor="lm")
    tw = d.textlength(title, font=font(20, "Semibold"))
    d.text((x + 22 + tw + 12, TOP + 13), sub, font=font(15), fill=MUTED, anchor="lm")
    img.paste(frame.resize((PW, PH), Image.LANCZOS), (x, y))
    edge = color if i == 1 else GRID
    d.rectangle((x - 2, y - 2, x + PW + 1, y + PH + 1), outline=edge, width=2)
    # Zoom region marker.
    d.rectangle((x + CROP[0] * s, y + CROP[1] * s, x + CROP[2] * s, y + CROP[3] * s), outline=TEXT, width=1)
    zy = y + PH + 20
    img.paste(frame.crop(CROP).resize((PW, ZH), Image.LANCZOS), (x, zy))
    d.rectangle((x - 2, zy - 2, x + PW + 1, zy + ZH + 1), outline=edge, width=2)
    if clip:
        continue
    # Dashed reference line at the sign's left edge in the previous frame, so the half-way shift is visible.
    lx = x + (EDGES[0] - CROP[0]) * PW / (CROP[2] - CROP[0])
    for yy in range(zy + 44, zy + ZH - 4, 14):
        d.line((lx, yy, lx, yy + 7), fill=TEXT, width=2)
    note = ("Sign edge %d px" % (EDGES[i] - EDGES[0])).replace("-", "−") if i else "Sign edge: reference"
    tw = d.textlength(note, font=font(15, "Medium"))
    d.rounded_rectangle((x + 12, zy + 10, x + 32 + tw, zy + 36), radius=6, fill=BG)
    d.text((x + 22, zy + 23), note, font=font(15, "Medium"), fill=TEXT, anchor="lm")
if clip:
    zoom = "a region picked by hand" if args.zoom else "the region where the two real frames differ most"
    lines = ["The zoom shows %s. The generator sees only those two frames:"
             " no motion vectors, depth or anything else from the game." % zoom,
             ("%s. 1920x1080 420v, MacBook Air M4: %s per generated frame on average, p95 %.1f ms."
              % (footage.source(stats), footage.per_frame(stats), stats["p95_ms"])) if footage.show_timing(stats)
             else "%s. 1920x1080 420v, interpolated on a MacBook Air M4 by the app's own code." % footage.source(stats)]
else:
    lines = ["The generated frame puts the sign 14 px left of the previous frame, half way to the next one (30 px). Luma PSNR against the true middle frame, over 120 frames:",
             "generated %.1f dB, repeating the previous frame %.1f dB, 50/50 blend %.1f dB. Synthetic scene from Tools/interpolation-demo, 1920x1080 420v, MacBook Air M4."
             % (stats["psnr_generated_db"], stats["psnr_repeat_db"], stats["psnr_blend_db"])]
d.text((M, H - 58), lines[0], font=font(17), fill=MUTED, anchor="lm")
d.text((M, H - 30), lines[1], font=font(17), fill=MUTED, anchor="lm")
# Real footage and the synthetic scene get separate files: the README shows both.
img.save(ASSETS / ("generated-frame.png" if clip else "generated-frame-synthetic.png"), optimize=True)
