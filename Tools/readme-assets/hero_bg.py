"""Draws the hero GIF's background (labels and frames outlines). Usage: hero_bg.py OUT_PNG"""
import sys
from PIL import Image, ImageDraw
from theme import *

W, PW, PH, M = 1000, 476, 268, 16
TOP = 62
H = TOP + PH + 46
img = Image.new("RGB", (W, H), BG)
d = ImageDraw.Draw(img)
lx, rx = M, W - M - PW

def label(x, dot, title, sub):
    d.ellipse((x, 22, x + 10, 32), fill=dot)
    d.text((x + 18, 27), title, font=font(19, "Semibold"), fill=TEXT, anchor="lm")
    tw = d.textlength(title, font=font(19, "Semibold"))
    d.text((x + 18 + tw + 10, 28), sub, font=font(14), fill=MUTED, anchor="lm")

label(lx, REAL, "30 fps input", "What the console sends")
label(rx, GENERATED, "60 fps output", "Every second frame generated")
for x in (lx, rx):
    d.rectangle((x - 1, TOP - 1, x + PW, TOP + PH), outline=GRID, width=1)
d.text((W / 2, TOP + PH + 24),
       "Played at half speed so the difference is visible  ·  Synthetic scene, interpolated on a MacBook Air M4 in 11.3 ms per frame",
       font=font(13), fill=MUTED, anchor="mm")
img.save(sys.argv[1])
