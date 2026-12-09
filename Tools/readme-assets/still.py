"""Draws docs/assets/generated-frame.png from the interpolation demo's output.

Usage: still.py DEMO_DIR   (DEMO_DIR holds source30/ and output60/, from Tools/interpolation-demo/run.sh --frames 121)
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw
from paths import ASSETS
from theme import *

D = Path(sys.argv[1]) / "output60"
frames = [Image.open(D / ("%04d.png" % n)).convert("RGB") for n in (138, 139, 140)]
CROP = (800, 430, 1600, 1030)  # 800 x 600 region with signs and the car
EDGES = (1045, 1031, 1015)  # Left edge of the ARCADE sign in each frame (measured from the PNGs)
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
labels = [(REAL, "Previous real frame", "t = 0 ms"),
          (GENERATED, "Generated frame", "t = 16.7 ms  ·  computed in 11.3 ms"),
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
    # Dashed reference line at the sign's left edge in the previous frame, so the half-way shift is visible.
    lx = x + (EDGES[0] - CROP[0]) * PW / (CROP[2] - CROP[0])
    for yy in range(zy + 44, zy + ZH - 4, 14):
        d.line((lx, yy, lx, yy + 7), fill=TEXT, width=2)
    note = ("Sign edge %d px" % (EDGES[i] - EDGES[0])).replace("-", "\u2212") if i else "Sign edge: reference"
    tw = d.textlength(note, font=font(15, "Medium"))
    d.rounded_rectangle((x + 12, zy + 10, x + 32 + tw, zy + 36), radius=6, fill=BG)
    d.text((x + 22, zy + 23), note, font=font(15, "Medium"), fill=TEXT, anchor="lm")
d.text((M, H - 58),
       "The generated frame puts the sign 14 px left of the previous frame, half way to the next one (30 px). Luma PSNR against the true middle frame, over 120 frames:",
       font=font(17), fill=MUTED, anchor="lm")
d.text((M, H - 30),
       "generated 33.9 dB, repeating the previous frame 19.9 dB, 50/50 blend 21.2 dB. Synthetic scene from Tools/interpolation-demo, 1920x1080 420v, MacBook Air M4.",
       font=font(17), fill=MUTED, anchor="lm")
img.save(ASSETS / "generated-frame.png", optimize=True)
