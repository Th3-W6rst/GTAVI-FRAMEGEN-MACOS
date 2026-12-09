"""Writes docs/assets/latency.svg."""
from paths import ASSETS
from theme import *

VIOLET = "#8C7AE6"
W, H = 1600, 566
FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Helvetica, Arial, sans-serif"
X0, BX, SCALE, BH = 28, 250, 10.2, 54  # Bar starts at BX; SCALE pixels per millisecond
out = []
add = out.append
add(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" font-family="{FONT}">')
add(f'<rect width="{W}" height="{H}" rx="18" fill="{BG}"/>')
add('<defs><pattern id="hatch" width="8" height="8" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
    f'<rect width="8" height="8" fill="{RESERVE}"/><line x1="0" y1="0" x2="0" y2="8" stroke="{BG}" stroke-width="3" stroke-opacity="0.3"/></pattern></defs>')
add(f'<text x="{X0}" y="52" font-size="26" font-weight="600" fill="{TEXT}">Latency budget, from frame arrival to light on the screen</text>')
add(f'<text x="{X0}" y="84" font-size="15" fill="{MUTED}">Measured on a MacBook Air M4 with the Metal drawing path. Each real frame waits for its generated predecessor to be shown first.</text>')

SEGMENTS = {
    "interp": ("Interpolation", 12.5, "12.5", GENERATED, None),
    "held": ("Real frame held behind the generated one", 16.7, "16.7", REAL, None),
    "reserve": ("Optional reserve", 16.7, "16.7", "url(#hatch)", RESERVE),
    "vsync": ("Wait for vsync", 12.0, "~12", DUPLICATE, None),
    "glass": ("Draw to glass", 49.0, "49", VIOLET, None),
}

def bar(y, label, keys, total, labels_above):
    add(f'<text x="{X0}" y="{y + BH / 2 - 4}" font-size="17" font-weight="600" fill="{TEXT}">{label[0]}</text>')
    add(f'<text x="{X0}" y="{y + BH / 2 + 18}" font-size="14" fill="{MUTED}">{label[1]}</text>')
    x = BX
    for k in keys:
        name, ms, value, fill, stroke = SEGMENTS[k]
        w = ms * SCALE
        add(f'<rect x="{x + 1}" y="{y}" width="{w - 2}" height="{BH}" rx="6" fill="{fill}"/>')
        if stroke:  # Patterned fill: give the number a solid backing.
            add(f'<rect x="{x + w / 2 - 26}" y="{y + BH / 2 - 13}" width="52" height="26" rx="13" fill="{BG}" fill-opacity="0.75"/>')
        add(f'<text x="{x + w / 2}" y="{y + BH / 2 + 6}" font-size="16" font-weight="600" fill="{TEXT}" text-anchor="middle">{value}</text>')
        if k in labels_above:
            # Alternate two label rows so long names never collide.
            lift = 0 if labels_above[k] == 0 else 24
            lx = x + 2
            add(f'<line x1="{lx}" y1="{y - 4}" x2="{lx}" y2="{y - 24 - lift}" stroke="{MUTED}" stroke-width="1.2"/>')
            add(f'<text x="{lx + 7}" y="{y - 13 - lift}" font-size="14" fill="{MUTED}">{name}</text>')
        x += w
    # Measured total; the segments add up to slightly less, the rest is scheduling jitter.
    end = BX + total * SCALE
    if end - x > 3:
        add(f'<rect x="{x + 1}" y="{y}" width="{end - x - 2}" height="{BH}" rx="4" fill="none" stroke="{MUTED}" stroke-dasharray="3 3"/>')
    add(f'<text x="{end + 18}" y="{y + BH / 2 + 9}" font-size="26" font-weight="700" fill="{TEXT}">{total:.0f} ms</text>')

bar(164, ("Reserve off", "Default"), ["interp", "held", "vsync", "glass"], 93, {"interp": 0, "held": 1, "vsync": 0, "glass": 1})
bar(300, ("Reserve on", "Smoother when frames run late"), ["interp", "held", "reserve", "vsync", "glass"], 108, {"reserve": 0})

# Axis.
ay = 300 + BH + 26
for ms in range(0, 111, 10):
    x = BX + ms * SCALE
    add(f'<line x1="{x}" y1="{164 - 50 if ms == 0 else ay - 8}" x2="{x}" y2="{ay - 2}" stroke="{GRID}" stroke-width="1"/>')
    add(f'<text x="{x}" y="{ay + 14}" font-size="13" fill="{MUTED}" text-anchor="middle">{ms} ms</text>')

ny = 478
add(f'<rect x="{X0}" y="{ny - 26}" width="{W - 2 * X0}" height="74" rx="12" fill="{PANEL}" stroke="{GRID}"/>')
add(f'<text x="{X0 + 20}" y="{ny}" font-size="15" font-weight="600" fill="{TEXT}">Before arrival, not in the bars</text>')
add(f'<text x="{X0 + 20}" y="{ny + 26}" font-size="14" fill="{MUTED}">USB transfer and conversion take 19 to 20 ms before a frame reaches the app. '
    'The capture card itself measures about 41.6 ms from HDMI input to the app (MS2131 firmware).</text>')
add(f'<text x="{W - X0 - 20}" y="{ny}" font-size="13" fill="{MUTED}" text-anchor="end">Dashed outline: measured total minus the listed stages</text>')
add('</svg>')
open(ASSETS / "latency.svg", "w").write("\n".join(out) + "\n")
