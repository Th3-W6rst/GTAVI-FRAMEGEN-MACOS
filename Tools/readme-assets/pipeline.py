"""Writes docs/assets/pipeline.svg.

The animation replays the frame lanes 20 times slower than real time: a cursor sweeps both lanes at the 60 Hz rhythm,
each card frame lands as it arrives (duplicates grey out and drop), and 93 ms later the screen lane fills with real
and generated frames in their place. The stages light up in order as the first frame passes through them.
"""
from paths import ASSETS
from svgdoc import Chart
from theme import *

W, H = 1600, 636
CW, CH, GAP, X0, Y0 = 232, 178, 32, 28, 120
SLOW = 20
SLOT = SLOW / 60  # Seconds of animation per 60 Hz frame.
T0 = 0.6  # When the first frame arrives.
LIGHT_GAP = 0.25
chart = Chart(W, H, '<marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="8" markerHeight="8" orient="auto">'
              f'<path d="M0,0 L10,5 L0,10 z" fill="{MUTED}"/></marker>')
add, anim = chart.add, chart.anim
add(f'<text x="{X0}" y="52" font-size="26" font-weight="600" fill="{TEXT}">From the capture card to the screen</text>')
add(f'<text x="{X0}" y="84" font-size="15" fill="{MUTED}">Each stage runs on its own queue, so a slow step never blocks capture. Times are measured on a MacBook Air M4.</text>')

# The last field is when the first frame reaches the stage, in ms after arrival (docs/MEASUREMENTS.md latency budget):
# classified and interpolated on arrival, queued for display after the 12.5 ms generation, drawn at 44 ms, on screen
# at 93 ms. The lights keep at least LIGHT_GAP between them so the first three stay apart.
stages = [
    ("Capture card", "USB, 1080p at 60 Hz", ["Uncompressed yuvs", "Arrives as 420v"], MUTED, None, 0),
    ("Capture queue", "Classify every frame", ["New or duplicate, from the", "change vs the noise floor"], REAL, None, 0),
    ("Delivery queue", "Interpolate the middle", ["VideoToolbox low-latency", "frame interpolation"], GENERATED, "~12 ms", 0),
    ("Display queue", "Generated, then real", ["Optional 1-frame reserve", "absorbs late frames"], RESERVE, "+16.7 ms", 12.5),
    ("CAMetalDisplayLink", "Draw on vsync", ["MetalFX upscale to", "the panel resolution"], MUTED, None, 44),
    ("Screen", "60 frames per second", ["Every second frame", "is generated"], MUTED, None, 93),
]
t = T0 - LIGHT_GAP
for i, (title, lead, lines, accent, badge, reach) in enumerate(stages):
    x = X0 + i * (CW + GAP)
    add(f'<rect x="{x}" y="{Y0}" width="{CW}" height="{CH}" rx="14" fill="{PANEL}" stroke="{GRID}"/>')
    # Lights up as the first frame reaches the stage, then fades back.
    glow = TEXT if accent == MUTED else accent
    t = max(t + LIGHT_GAP, T0 + reach / 1000 * SLOW)
    add(f'<rect x="{x}" y="{Y0}" width="{CW}" height="{CH}" rx="14" fill="{glow}" fill-opacity="0.07" stroke="{glow}" '
        f'stroke-width="2" opacity="0"{anim((t, "opacity:0"), (t + 0.15, "opacity:1"), (t + 0.45, "opacity:1"), (t + 1.3, "opacity:0"))}/>')
    add(f'<rect x="{x + 20}" y="{Y0 + 22}" width="28" height="5" rx="2.5" fill="{accent}"/>')
    add(f'<text x="{x + 20}" y="{Y0 + 58}" font-size="19" font-weight="600" fill="{TEXT}">{title}</text>')
    add(f'<text x="{x + 20}" y="{Y0 + 86}" font-size="15" fill="{TEXT}">{lead}</text>')
    for j, line in enumerate(lines):
        add(f'<text x="{x + 20}" y="{Y0 + 118 + j * 21}" font-size="14" fill="{MUTED}">{line}</text>')
    if badge:
        dash = ' stroke-dasharray="4 3"' if accent == RESERVE else ""
        add(f'<rect x="{x + CW - 96}" y="{Y0 + 14}" width="80" height="24" rx="12" fill="{BG}" stroke="{accent}"{dash}/>')
        add(f'<text x="{x + CW - 56}" y="{Y0 + 31}" font-size="13" font-weight="600" fill="{TEXT}" text-anchor="middle">{badge}</text>')
    if i < len(stages) - 1:
        add(f'<line x1="{x + CW + 4}" y1="{Y0 + CH / 2}" x2="{x + CW + GAP - 4}" y2="{Y0 + CH / 2}" stroke="{MUTED}" stroke-width="2" marker-end="url(#arrow)"/>')

# Frame lanes: what comes in and what goes out, for a game running at 30 fps. x is time: one cell per 60 Hz frame.
S, LX = 58, 250
LAG = 93 / (1000 / 60) * S  # 93 ms from arrival to glass, in slots of 16.7 ms
pop = lambda t: anim((t, "opacity:0;transform:scale(.6)"), (t + 0.5, "opacity:1;transform:scale(1)"), origin="50% 50%")

def cell(x, y, text, color, dim):
    fill = color if not dim else PANEL
    return (f'<rect x="{x}" y="{y}" width="{S - 6}" height="44" rx="8" fill="{fill}" stroke="{color}" stroke-width="{2 if dim else 0}"/>'
            f'<text x="{x + (S - 6) / 2}" y="{y + 28}" font-size="15" font-weight="600" fill="{TEXT if not dim else MUTED}" text-anchor="middle">{text}</text>')

def lane(y, label, sub, cells, offset):
    add(f'<text x="{X0}" y="{y + 20}" font-size="16" font-weight="600" fill="{TEXT}">{label}</text>')
    add(f'<text x="{X0}" y="{y + 40}" font-size="13" fill="{MUTED}">{sub}</text>')
    for k, (text, color, dim) in enumerate(cells):
        cx = LX + offset + k * S
        t = T0 + (offset / S + k) * SLOT
        add(f'<g{pop(t)}>{cell(cx, y, text, color, dim)}</g>')
        if dim:  # A duplicate lands looking like the real frame, then the classifier greys it out and drops it.
            add(f'<g opacity="0"{anim((t, "opacity:0;transform:scale(.6)"), (t + 0.4, "opacity:1;transform:scale(1)"), (t + 0.5, "opacity:1;transform:scale(1)"), (t + 1.1, "opacity:0;transform:scale(1)"), origin="50% 50%")}>'
                f'{cell(cx, y, text, REAL, False)}</g>')

add('<g class="play">')
letters = "ABCDEFGHIJ"
incoming = []
for c in letters[:7]:
    incoming += [(c, REAL, False), (c, DUPLICATE, True)]
lane(360, "Arrives from the card", "60 Hz, game at 30 fps", incoming, 0)
outgoing = []
for a, b in zip(letters[:6], letters[1:7]):
    outgoing += [(a, REAL, False), (a + b, GENERATED, False)]
lane(484, "Reaches the screen", "60 Hz, every frame distinct", outgoing[:12], LAG)

# Bracket from the arrival of A to its first appearance on screen, shown as A reaches the screen.
t = T0 + LAG / S * SLOT
ax, bx = LX + (S - 6) / 2, LX + LAG + (S - 6) / 2
add(f'<g{anim((t, "opacity:0"), (t + 0.6, "opacity:1"))}>')
add(f'<path d="M{ax},{410} L{ax},{447} L{bx},{447} L{bx},{480}" fill="none" stroke="{MUTED}" stroke-width="1.5" stroke-dasharray="4 4" marker-end="url(#arrow)"/>')
add(f'<rect x="{(ax + bx) / 2 - 140}" y="{434}" width="280" height="26" rx="13" fill="{BG}"/>')
add(f'<text x="{(ax + bx) / 2}" y="{452}" font-size="14" fill="{TEXT}" text-anchor="middle">93 ms arrival to glass (108 with reserve)</text>')
add('</g>')

# The clock: a cursor sweeping both lanes at the slowed 60 Hz rhythm. Each cell appears as the cursor reaches it.
sweep = LAG + 12 * S
t1 = T0 + sweep / S * SLOT
add(f'<line x1="{LX - 3}" y1="352" x2="{LX - 3}" y2="538" stroke="{TEXT}" stroke-width="1.5" opacity="0"'
    f'{anim((T0 - 0.3, "opacity:0;transform:translateX(0)"), (T0, "opacity:.55;transform:translateX(0)"), (t1, f"opacity:.55;transform:translateX({sweep:.1f}px)"), (t1 + 0.4, f"opacity:0;transform:translateX({sweep:.1f}px)"), linear=True)}/>')
add('</g>')
add(f'<text x="{W - X0}" y="{386}" font-size="13" fill="{MUTED}" text-anchor="end">Animation slowed {SLOW}x</text>')

# Legend for the lanes.
ly = 588
items = [(REAL, False, "Real frame"), (DUPLICATE, True, "Duplicate (dropped)"), (GENERATED, False, "Generated in-between frame")]
x = LX
for color, dim, text in items:
    add(f'<rect x="{x}" y="{ly}" width="18" height="18" rx="4" fill="{PANEL if dim else color}" stroke="{color}" stroke-width="{2 if dim else 0}"/>')
    add(f'<text x="{x + 28}" y="{ly + 14}" font-size="14" fill="{MUTED}">{text}</text>')
    x += 28 + len(text) * 8 + 40
chart.save(ASSETS / "pipeline.svg")
