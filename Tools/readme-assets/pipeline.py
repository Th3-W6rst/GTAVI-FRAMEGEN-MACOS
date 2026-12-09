"""Writes docs/assets/pipeline.svg."""
from paths import ASSETS
from theme import *

W, H = 1600, 636
CW, CH, GAP, X0, Y0 = 232, 178, 32, 28, 120
FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Helvetica, Arial, sans-serif"
out = []
add = out.append
add(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" font-family="{FONT}">')
add(f'<rect width="{W}" height="{H}" rx="18" fill="{BG}"/>')
add('<defs><marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="8" markerHeight="8" orient="auto">'
    f'<path d="M0,0 L10,5 L0,10 z" fill="{MUTED}"/></marker></defs>')
add(f'<text x="{X0}" y="52" font-size="26" font-weight="600" fill="{TEXT}">From the capture card to the screen</text>')
add(f'<text x="{X0}" y="84" font-size="15" fill="{MUTED}">Each stage runs on its own queue, so a slow step never blocks capture. Times are measured on a MacBook Air M4.</text>')

stages = [
    ("Capture card", "USB, 1080p at 60 Hz", ["Uncompressed yuvs", "Arrives as 420v"], MUTED, None),
    ("Capture queue", "Classify every frame", ["New or duplicate, from the", "change vs the noise floor"], REAL, None),
    ("Delivery queue", "Interpolate the middle", ["VideoToolbox low-latency", "frame interpolation"], GENERATED, "~12 ms"),
    ("Display queue", "Generated, then real", ["Optional 1-frame reserve", "absorbs late frames"], RESERVE, "+16.7 ms"),
    ("CAMetalDisplayLink", "Draw on vsync", ["MetalFX upscale to", "the panel resolution"], MUTED, None),
    ("Screen", "60 frames per second", ["Every second frame", "is generated"], MUTED, None),
]
for i, (title, lead, lines, accent, badge) in enumerate(stages):
    x = X0 + i * (CW + GAP)
    add(f'<rect x="{x}" y="{Y0}" width="{CW}" height="{CH}" rx="14" fill="{PANEL}" stroke="{GRID}"/>')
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

# Frame lanes: what comes in and what goes out, for a game running at 30 fps.
S, LX = 58, 250
def lane(y, label, sub, cells, offset):
    add(f'<text x="{X0}" y="{y + 20}" font-size="16" font-weight="600" fill="{TEXT}">{label}</text>')
    add(f'<text x="{X0}" y="{y + 40}" font-size="13" fill="{MUTED}">{sub}</text>')
    for k, (text, color, dim) in enumerate(cells):
        cx = LX + offset + k * S
        fill = color if not dim else PANEL
        add(f'<rect x="{cx}" y="{y}" width="{S - 6}" height="44" rx="8" fill="{fill}" stroke="{color}" stroke-width="{2 if dim else 0}"/>')
        add(f'<text x="{cx + (S - 6) / 2}" y="{y + 28}" font-size="15" font-weight="600" fill="{TEXT if not dim else MUTED}" text-anchor="middle">{text}</text>')

letters = "ABCDEFGHIJ"
incoming = []
for c in letters[:7]:
    incoming += [(c, REAL, False), (c, DUPLICATE, True)]
lane(360, "Arrives from the card", "60 Hz, game at 30 fps", incoming, 0)
outgoing = []
for a, b in zip(letters[:6], letters[1:7]):
    outgoing += [(a, REAL, False), (a + b, GENERATED, False)]
LAG = 93 / (1000 / 60) * S  # 93 ms from arrival to glass, in slots of 16.7 ms
lane(484, "Reaches the screen", "60 Hz, every frame distinct", outgoing[:12], LAG)
# Bracket from the arrival of A to its first appearance on screen.
ax, bx = LX + (S - 6) / 2, LX + LAG + (S - 6) / 2
add(f'<path d="M{ax},{410} L{ax},{447} L{bx},{447} L{bx},{480}" fill="none" stroke="{MUTED}" stroke-width="1.5" stroke-dasharray="4 4" marker-end="url(#arrow)"/>')
add(f'<rect x="{(ax + bx) / 2 - 140}" y="{434}" width="280" height="26" rx="13" fill="{BG}"/>')
add(f'<text x="{(ax + bx) / 2}" y="{452}" font-size="14" fill="{TEXT}" text-anchor="middle">93 ms arrival to glass (108 with reserve)</text>')

# Legend for the lanes.
ly = 588
items = [(REAL, False, "Real frame"), (DUPLICATE, True, "Duplicate (dropped)"), (GENERATED, False, "Generated in-between frame")]
x = LX
for color, dim, text in items:
    add(f'<rect x="{x}" y="{ly}" width="18" height="18" rx="4" fill="{PANEL if dim else color}" stroke="{color}" stroke-width="{2 if dim else 0}"/>')
    add(f'<text x="{x + 28}" y="{ly + 14}" font-size="14" fill="{MUTED}">{text}</text>')
    x += 28 + len(text) * 8 + 40
add('</svg>')
open(ASSETS / "pipeline.svg", "w").write("\n".join(out) + "\n")
