"""Draws the repository's social preview: docs/assets/social-preview.png, 1280x640 (GitHub's size for it).

Usage: social.py SOURCE [--at SECONDS] [--out PNG]

SOURCE is a frame (PNG or JPEG) or a video, from which ffmpeg takes the frame at --at seconds (default 0).
The footage fills the card, darkened on the left where the text sits. GitHub crops the card on some pages, so
all text stays inside an 80 px margin.
"""
import argparse
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

import paths
from footage import CREDIT
from theme import *

W, H, MARGIN = 1280, 640, 80
VIDEO_SUFFIXES = {".mp4", ".mov", ".m4v", ".mkv", ".webm"}


def load_frame(source, at):
    """The footage frame as an RGB image: the file itself, or one frame of a video."""
    if source.suffix.lower() not in VIDEO_SUFFIXES:
        return Image.open(source).convert("RGB")
    with tempfile.TemporaryDirectory() as scratch:
        png = Path(scratch) / "frame.png"
        subprocess.run(["ffmpeg", "-v", "error", "-ss", str(at), "-i", str(source), "-frames:v", "1", str(png)],
                       check=True)
        return Image.open(png).convert("RGB")


def cover(img, width, height):
    """Scales the image to fill width x height and crops the overflow evenly."""
    scale = max(width / img.width, height / img.height)
    img = img.resize((round(img.width * scale), round(img.height * scale)), Image.LANCZOS)
    left, top = (img.width - width) // 2, (img.height - height) // 2
    return img.crop((left, top, left + width, top + height))


def shade(img):
    """Darkens the left (under the text) and the bottom with the theme's background colour."""
    x = np.linspace(0, W - 1, W)[None, :]
    y = np.linspace(0, H - 1, H)[:, None]
    left = np.clip(1 - x / 900, 0, 1) ** 1.2             # Opaque on the left, clear by x = 900
    bottom = np.clip((y - 380) / (H - 380), 0, 1)        # Fades in over the bottom 260 px
    mask = np.clip(0.18 + 0.82 * left + 0.55 * bottom, 0, 1)
    background = np.array([int(BG[i:i + 2], 16) for i in (1, 3, 5)])
    shaded = np.asarray(img, dtype=float) * (1 - mask[..., None]) + background * mask[..., None]
    return Image.fromarray(shaded.round().astype("uint8"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("--at", type=float, default=0)
    parser.add_argument("--out", type=Path, default=paths.ASSETS / "social-preview.png")
    args = parser.parse_args()

    img = shade(cover(load_frame(args.source, args.at), W, H))
    d = ImageDraw.Draw(img)

    d.text((MARGIN, 96), "GTAVI-FRAMEGEN-MACOS", font=font(24, "Semibold"), fill=MUTED, anchor="lm")
    d.text((MARGIN - 4, 214), "FrameGen", font=font(128, "Bold"), fill=TEXT, anchor="ls")

    # Real and generated frames alternating, the way they leave the app.
    for i in range(8):
        x = MARGIN + i * 34
        d.rounded_rectangle((x, 250, x + 26, 262), radius=3, fill=REAL if i % 2 == 0 else GENERATED)

    d.text((MARGIN, 322), "30 fps console games", font=font(44, "Semibold"), fill=TEXT, anchor="lm")
    d.text((MARGIN, 378), "at 60 fps on a Mac", font=font(44, "Semibold"), fill=TEXT, anchor="lm")

    x, y = MARGIN, 484
    for i, (big, small) in enumerate((("60 fps", ""), ("~12 ms", " per frame"), ("MetalFX", " 4K"))):
        if i:
            d.ellipse((x + 14, y - 4, x + 22, y + 4), fill=DUPLICATE)
            x += 36
        color = (REAL, GENERATED, RESERVE)[i]
        d.text((x, y), big, font=font(34, "Bold"), fill=color, anchor="lm")
        x += d.textlength(big, font=font(34, "Bold"))
        if small:
            d.text((x, y), small, font=font(34), fill=TEXT, anchor="lm")
            x += d.textlength(small, font=font(34))

    d.text((W - MARGIN, H - 60), CREDIT, font=font(18), fill=MUTED, anchor="rm")
    d.text((MARGIN, H - 60), "Free and open source  ·  macOS 26+  ·  Apple Silicon", font=font(18), fill=MUTED, anchor="lm")

    args.out.parent.mkdir(parents=True, exist_ok=True)
    img.save(args.out, optimize=True)
    print("Wrote", args.out)


if __name__ == "__main__":
    main()
