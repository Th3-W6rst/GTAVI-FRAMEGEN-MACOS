"""Writes docs/assets/latency.svg.

The animation runs both bars on one clock, 40 times slower than real time: each stage grows in the order it happens and
ends when it ends in reality, so the reserve visibly pushes the second bar 16.7 ms later. Then the totals appear.
"""
from paths import ASSETS
from svgdoc import Chart
from theme import *

VIOLET = "#8C7AE6"
W, H = 1600, 566
X0, BX, SCALE, BH = 28, 250, 10.2, 54  # Bar starts at BX; SCALE pixels per millisecond
SLOW = 40
T0 = 0.6  # When the frame arrives, in seconds of animation.
at = lambda ms: T0 + ms / 1000 * SLOW
chart = Chart(W, H, '<pattern id="hatch" width="8" height="8" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
              f'<rect width="8" height="8" fill="{RESERVE}"/><line x1="0" y1="0" x2="0" y2="8" stroke="{BG}" stroke-width="3" stroke-opacity="0.3"/></pattern>')
add, anim = chart.add, chart.anim
fade = lambda t, length=0.4: anim((t, "opacity:0"), (t + length, "opacity:1"))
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
    x, start = BX, 0
    for k in keys:
        name, ms, value, fill, stroke = SEGMENTS[k]
        w = ms * SCALE
        # The segment grows from its left edge over the time the stage takes; its name shows as it starts and its
        # duration once it has mostly grown.
        t0, t1 = at(start), at(start + ms)
        add(f'<rect x="{x + 1}" y="{y}" width="{w - 2}" height="{BH}" rx="6" fill="{fill}"'
            f'{anim((t0, "transform:scaleX(0)"), (t1, "transform:scaleX(1)"), origin="0 50%")}/>')
        add(f'<g{fade(t0 + (t1 - t0) / 2)}>')
        if stroke:  # Patterned fill: give the number a solid backing.
            add(f'<rect x="{x + w / 2 - 26}" y="{y + BH / 2 - 13}" width="52" height="26" rx="13" fill="{BG}" fill-opacity="0.75"/>')
        add(f'<text x="{x + w / 2}" y="{y + BH / 2 + 6}" font-size="16" font-weight="600" fill="{TEXT}" text-anchor="middle">{value}</text>')
        add('</g>')
        if k in labels_above:
            # Alternate two label rows so long names never collide.
            lift = 0 if labels_above[k] == 0 else 24
            lx = x + 2
            add(f'<g{fade(t0)}><line x1="{lx}" y1="{y - 4}" x2="{lx}" y2="{y - 24 - lift}" stroke="{MUTED}" stroke-width="1.2"/>')
            add(f'<text x="{lx + 7}" y="{y - 13 - lift}" font-size="14" fill="{MUTED}">{name}</text></g>')
        x += w
        start += ms
    # Measured total; the segments add up to slightly less, the rest is scheduling jitter.
    end = BX + total * SCALE
    if end - x > 3:
        add(f'<rect x="{x + 1}" y="{y}" width="{end - x - 2}" height="{BH}" rx="4" fill="none" stroke="{MUTED}" stroke-dasharray="3 3"{fade(at(start))}/>')
    t = at(total)
    add(f'<text x="{end + 18}" y="{y + BH / 2 + 9}" font-size="26" font-weight="700" fill="{TEXT}"'
        f'{anim((t, "opacity:0;transform:translateX(-14px)"), (t + 0.7, "opacity:1;transform:translateX(0)"))}>{total:.0f} ms</text>')

add('<g class="play">')
bar(164, ("Reserve off", "Default"), ["interp", "held", "vsync", "glass"], 93, {"interp": 0, "held": 1, "vsync": 0, "glass": 1})
bar(300, ("Reserve on", "Smoother when frames run late"), ["interp", "held", "reserve", "vsync", "glass"], 108, {"reserve": 0})
add('</g>')

# Axis.
ay = 300 + BH + 26
for ms in range(0, 111, 10):
    x = BX + ms * SCALE
    add(f'<line x1="{x}" y1="{164 - 50 if ms == 0 else ay - 8}" x2="{x}" y2="{ay - 2}" stroke="{GRID}" stroke-width="1"/>')
    add(f'<text x="{x}" y="{ay + 14}" font-size="13" fill="{MUTED}" text-anchor="middle">{ms} ms</text>')
add(f'<text x="{W - X0}" y="{ay + 14}" font-size="13" fill="{MUTED}" text-anchor="end">Animation slowed {SLOW}x</text>')

ny = 478
add(f'<rect x="{X0}" y="{ny - 26}" width="{W - 2 * X0}" height="74" rx="12" fill="{PANEL}" stroke="{GRID}"/>')
add(f'<text x="{X0 + 20}" y="{ny}" font-size="15" font-weight="600" fill="{TEXT}">Before arrival, not in the bars</text>')
add(f'<text x="{X0 + 20}" y="{ny + 26}" font-size="14" fill="{MUTED}">USB transfer and conversion take 19 to 20 ms before a frame reaches the app. '
    'The capture card itself measures about 41.6 ms from HDMI input to the app (MS2131 firmware).</text>')
add(f'<text x="{W - X0 - 20}" y="{ny}" font-size="13" fill="{MUTED}" text-anchor="end">Dashed outline: measured total minus the listed stages</text>')
chart.save(ASSETS / "latency.svg")
