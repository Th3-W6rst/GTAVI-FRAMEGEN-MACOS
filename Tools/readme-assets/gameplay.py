"""Builds gameplay-60.webp: the 60 fps output alone, every image included (generated ones too), with the footage
credit in the corner. Usage: gameplay.py DEMO_DIR

Animated WebP rather than GIF: GIF delays are whole hundredths of a second and browsers slow anything under
2 cs down to 10 cs, so a GIF cannot play at 60 fps; and real footage at 960 px takes about 5 times more space
as a GIF (measured: 38.8 MB for 4 s, against 7.5 MB as WebP). WebP delays are in milliseconds (17, 17, 16...).
The file is kept under 9.5 MB: when it comes out larger, it is rebuilt at a lower quality, then shorter or narrower.
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw
import footage
from paths import ASSETS
from theme import *

DEMO = Path(sys.argv[1])
OUT = ASSETS / "gameplay-60.webp"
LIMIT = 9_500_000
SETTINGS = [(960, 4, 75), (960, 4, 60), (960, 3, 60), (800, 3, 60), (640, 3, 50)]  # Width, seconds, quality.
available = len(list((DEMO / "output60").glob("*.png")))


def credit(frame):
    d = ImageDraw.Draw(frame, "RGBA")
    f = font(13, "Medium")
    tw = d.textlength(footage.CREDIT, font=f)
    x1, y1 = frame.width - 10, frame.height - 10
    d.rounded_rectangle((x1 - tw - 16, y1 - 24, x1, y1), radius=5, fill=(14, 12, 21, 170))
    d.text((x1 - 8, y1 - 12), footage.CREDIT, font=f, fill=TEXT, anchor="rm")
    return frame


cache = {}
for width, seconds, quality in SETTINGS:
    count = min(available, seconds * 60)
    if (width, count) not in cache:
        cache.clear()
        cache[(width, count)] = [
            credit(Image.open(DEMO / "output60" / ("%04d.png" % n)).convert("RGB").resize((width, width * 9 // 16), Image.LANCZOS))
            for n in range(count)]
    frames = cache[(width, count)]
    durations = [round((n + 1) * 1000 / 60) - round(n * 1000 / 60) for n in range(count)]
    frames[0].save(OUT, save_all=True, append_images=frames[1:], duration=durations, loop=0, quality=quality, method=4)
    size = OUT.stat().st_size
    print("  %s with [%d px, %d s, quality %d]: %.1f MB" % (OUT.name, width, seconds, quality, size / 1e6))
    if size <= LIMIT:
        break
else:
    print("Warning: %s is still above %.1f MB with the last setting." % (OUT.name, LIMIT / 1e6), file=sys.stderr)
