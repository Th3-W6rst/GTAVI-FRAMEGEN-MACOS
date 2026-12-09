"""Shared palette and fonts for the README visuals."""
from PIL import ImageFont

BG = "#0E0C15"
PANEL = "#17141F"
GRID = "#2A2638"
TEXT = "#ECE8F4"
MUTED = "#9C95AE"
REAL = "#EE4E9B"       # Real / new frames
GENERATED = "#16A6C8"  # Generated frames, interpolation
RESERVE = "#CC9125"    # Optional reserve, waits
DUPLICATE = "#5E5873"  # Duplicate frames (neutral)

def font(size, weight="Regular"):
    f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", size)
    try:
        f.set_variation_by_name(weight)
    except Exception:
        pass
    return f
