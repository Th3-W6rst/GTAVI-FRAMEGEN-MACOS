"""Draws docs/assets/cadence.svg: the cadence classifier run over two real capture-card recordings.

The animation replays the recordings 6 times slower than real time: the bars rise one per captured frame along the
time axis, take their class (new or duplicate) as they land, and the threshold draws along with them, since the
classifier computes it frame by frame. Each annotation appears when the frame it explains lands.
"""
import math
from cadence_port import Cadence, classify
from paths import ASSETS, RECORDINGS
from svgdoc import Chart
from theme import *

W, H = 1600, 930
X0, LEFT, RIGHT = 28, 96, 1572  # Text margin, then the plot area's left and right edges.
FRAMES, BAR = 60, 0.62  # Frames per panel (1 s at 60 Hz), bar width in frames.
SLOW = 6
STEP = SLOW / 60  # Seconds of animation between two captured frames.
T0, RISE, LAND = 0.5, 0.45, 0.25  # First bar, rise time, and when a bar takes its class during the rise.
chart = Chart(W, H)
add, anim = chart.add, chart.anim

add(f'<text x="{X0}" y="52" font-size="26" font-weight="600" fill="{TEXT}">New or duplicate? Real capture-card recordings, frame by frame</text>')
add(f'<text x="{X0}" y="84" font-size="15" fill="{MUTED}">Each bar is one captured frame at 60 Hz; its height is the change from the previous frame (log scale).</text>')
add(f'<text x="{X0}" y="108" font-size="15" fill="{MUTED}">A frame is new when it clears the dashed line: {Cadence.noiseMargin}× the noise floor '
    f'(25th percentile of the last {Cadence.noiseFloorWindow} frames) + {Cadence.exactRepeatThreshold:.0f}.</text>')

def diamond(cx, cy, r=7):
    return f'<path d="M{cx:.1f},{cy - r:.1f} L{cx + r:.1f},{cy:.1f} L{cx:.1f},{cy + r:.1f} L{cx - r:.1f},{cy:.1f} Z" fill="{RESERVE}" stroke="{BG}" stroke-width="1.5"'

# Legend.
ly, x = 146, X0
for kind, text in [("new", "New frame"), ("duplicate", "Duplicate"), ("repeat", "Exact repeat from the card"), ("threshold", "New-frame threshold")]:
    if kind == "repeat":
        add(diamond(x + 10, ly - 5) + "/>")
    elif kind == "threshold":
        add(f'<line x1="{x}" y1="{ly - 5}" x2="{x + 22}" y2="{ly - 5}" stroke="{TEXT}" stroke-opacity="0.75" stroke-width="1.5" stroke-dasharray="4 3"/>')
    else:
        add(f'<rect x="{x}" y="{ly - 13}" width="22" height="16" rx="2" fill="{REAL if kind == "new" else DUPLICATE}"/>')
    add(f'<text x="{x + 32}" y="{ly}" font-size="15" fill="{TEXT}">{text}</text>')
    x += 32 + len(text) * 8 + 44
add(f'<text x="{W - X0}" y="{ly}" font-size="13" fill="{MUTED}" text-anchor="end">Animation slowed {SLOW}x</text>')

def panel(top, path, start, ylim, title, note, annotate=()):
    values, readings = classify(RECORDINGS / path)
    bottom = top + 238
    lo, hi = (math.log(v) for v in ylim)
    Y = lambda v: bottom - (math.log(v) - lo) / (hi - lo) * (bottom - top)
    X = lambda x: LEFT + (x - start + 0.8) / (FRAMES + 0.6) * (RIGHT - LEFT)
    landed = lambda x: T0 + (x - start) * STEP + LAND  # When frame x's bar lands and takes its class.

    add(f'<text x="{X0}" y="{top - 56}" font-size="19" font-weight="600" fill="{TEXT}">{title}</text>')
    add(f'<text x="{X0}" y="{top - 32}" font-size="14" fill="{MUTED}">{note}</text>')
    for t in (100, 300, 1000, 3000):
        if ylim[0] < t < ylim[1]:
            add(f'<line x1="{LEFT}" y1="{Y(t):.1f}" x2="{RIGHT}" y2="{Y(t):.1f}" stroke="{GRID}"/>')
            add(f'<text x="{LEFT - 12}" y="{Y(t) + 5:.1f}" font-size="14" fill="{MUTED}" text-anchor="end">{t:,}</text>')
    add(f'<line x1="{LEFT}" y1="{bottom}" x2="{RIGHT}" y2="{bottom}" stroke="{GRID}"/>')
    for x in range(start, start + FRAMES, 10):
        add(f'<text x="{X(x):.1f}" y="{bottom + 24}" font-size="14" fill="{MUTED}" text-anchor="middle">{(x - start) / 60 * 1000:.0f} ms</text>')

    add('<g class="play">')
    half = BAR / 2 * (X(1) - X(0))
    for x in range(start, start + FRAMES):
        v, t = values[x], landed(x)
        if v * v < Cadence.exactRepeatThreshold:  # Exact repeat from the card: no change at all, cannot sit on a log axis.
            add(diamond(X(x), Y(ylim[0] * 1.25)) + anim((t - 0.1, "opacity:0;transform:scale(0)"), (t + 0.4, "opacity:1;transform:scale(1)"), origin="50% 50%") + "/>")
            continue
        color = REAL if readings[x].isNewFrame else DUPLICATE
        # Rises in a neutral grey, then takes its class as it lands.
        add(f'<rect x="{X(x) - half:.1f}" y="{Y(v):.1f}" width="{2 * half:.1f}" height="{bottom - Y(v):.1f}" fill="{color}"'
            + anim((t - LAND, f"transform:scaleY(0);fill:{MUTED}"), (t - 0.05, f"fill:{MUTED}"), (t - LAND + RISE, f"transform:scaleY(1);fill:{color}"), origin="50% 100%") + "/>")

    # The threshold, one step per frame, drawn as each frame lands. Dash offsets keep the pattern continuous.
    thr = {x: Y(math.sqrt(readings[x].threshold)) for x in range(start, start + FRAMES)}
    run = 0.0
    for x in range(start, start + FRAMES):
        x1, x2 = X(max(x - 0.5, start)), X(min(x + 0.5, start + FRAMES - 1))
        rise = abs(thr[x] - thr[x - 1]) if x > start else 0
        d = (f"M{x1:.1f},{thr[x - 1]:.1f} V{thr[x]:.1f}" if rise else f"M{x1:.1f},{thr[x]:.1f}") + f" H{x2:.1f}"
        t = landed(x)
        add(f'<path d="{d}" fill="none" stroke="{TEXT}" stroke-opacity="0.75" stroke-width="1.5" stroke-dasharray="4 3" stroke-dashoffset="{run % 7:.1f}"'
            + anim((t, "opacity:0"), (t + 0.3, "opacity:1")) + "/>")
        run += rise + x2 - x1

    for x, y, text, tx, ty in annotate:
        bx, by, bw, bh = X(tx), Y(ty) - 17, len(text) * 7.3 + 24, 34
        px, py = X(x), Y(y) - (10 if y <= ylim[0] * 1.25 else 3)
        # Leader from the box's centre towards the point, starting at the box's bottom edge.
        cx, cy = bx + bw / 2, by + bh / 2
        sx = cx + (by + bh - cy) / (py - cy) * (px - cx)
        t = landed(x)
        add(f'<g{anim((t, "opacity:0;transform:translateY(8px)"), (t + 0.6, "opacity:1;transform:translateY(0)"))}>'
            f'<line x1="{sx:.1f}" y1="{by + bh}" x2="{px:.1f}" y2="{py:.1f}" stroke="{MUTED}" stroke-width="1.2"/>'
            f'<rect x="{bx:.1f}" y="{by:.1f}" width="{bw:.1f}" height="{bh}" rx="7" fill="{PANEL}" stroke="{GRID}"/>'
            f'<text x="{bx + 12:.1f}" y="{by + 22:.1f}" font-size="15" fill="{TEXT}">{text}</text></g>')
    add('</g>')

panel(262, "game-30fps.txt", 1000, (40, 9000), "Game at 30 fps: new and duplicate alternate",
      "game-30fps.txt, 1 s out of 7,097 frames (2 min). The classifier holds 30 fps mode on 95% of the recording.")
panel(640, "game-card-repeats.txt", 4422, (40, 4000), "Capture card repeats a frame, then skips one",
      "game-card-repeats.txt, 1 s out of 10,800 frames (3 min). Slow scene, so new frames sit closer to the noise floor.",
      annotate=[(4432, 50, "Card resends the same frame (change = 0)", 4424.5, 1900),
                (4434, 360, "Then drops a duplicate: two new frames in a row", 4441, 1900)])
chart.save(ASSETS / "cadence.svg")
