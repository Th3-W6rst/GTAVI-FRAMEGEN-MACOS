"""Draws docs/assets/cadence.png: the cadence classifier run over two real capture-card recordings."""
import math
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager
from matplotlib.lines import Line2D
from matplotlib.patches import Patch
from cadence_port import Cadence, classify
from paths import ASSETS, RECORDINGS
from theme import *

font_manager.fontManager.addfont("/System/Library/Fonts/SFNS.ttf")
plt.rcParams.update({
    "font.family": "System Font", "font.size": 13, "text.color": TEXT, "axes.labelcolor": MUTED,
    "xtick.color": MUTED, "ytick.color": MUTED, "axes.edgecolor": GRID, "figure.facecolor": BG, "axes.facecolor": BG,
})

def panel(ax, path, start, count, ylim, title, note, annotate=None):
    values, readings = classify(RECORDINGS / path)
    xs = range(start, start + count)
    for x in xs:
        v = values[x]
        new = readings[x].isNewFrame
        if v * v < Cadence.exactRepeatThreshold:  # Exact repeat from the card: no change at all, cannot sit on a log axis.
            ax.plot(x, ylim[0] * 1.25, marker="D", ms=9, color=RESERVE, mec=BG, mew=1.5, zorder=4)
            continue
        ax.bar(x, v - ylim[0], bottom=ylim[0], width=0.62, color=REAL if new else DUPLICATE, zorder=3)
    thr = [math.sqrt(readings[x].threshold) for x in xs]
    ax.step(list(xs), thr, where="mid", color=TEXT, lw=1.2, ls=(0, (4, 3)), alpha=0.75, zorder=5)
    ax.set_yscale("log")
    ax.set_ylim(*ylim)
    ax.set_xlim(start - 0.8, start + count - 0.2)
    ax.grid(axis="y", color=GRID, lw=0.8, zorder=0)
    ax.minorticks_off()
    ax.spines[["top", "right", "left"]].set_visible(False)
    ax.tick_params(axis="both", length=0)
    ax.set_yticks([t for t in (100, 300, 1000, 3000) if ylim[0] < t < ylim[1]])
    ax.set_yticklabels([f"{t:,}" for t in ax.get_yticks()])
    ticks = [x for x in xs if (x - start) % 10 == 0]
    ax.set_xticks(ticks)
    ax.set_xticklabels([f"{(x - start) / 60 * 1000:.0f} ms" for x in ticks])
    ax.set_title(title, loc="left", fontsize=17, color=TEXT, pad=26)
    ax.text(0, 1.035, note, transform=ax.transAxes, fontsize=12.5, color=MUTED, va="bottom")
    for x, y, text, tx, ty in annotate or []:
        ax.annotate(text, xy=(x, y), xytext=(tx, ty), color=TEXT, fontsize=12.5, ha="left", va="center",
                    arrowprops=dict(arrowstyle="-", color=MUTED, lw=1), zorder=6,
                    bbox=dict(boxstyle="round,pad=0.35", fc=PANEL, ec=GRID))
    return values, readings

fig, (a, b) = plt.subplots(2, 1, figsize=(15, 9.4), dpi=120)
fig.subplots_adjust(left=0.065, right=0.985, top=0.73, bottom=0.07, hspace=0.62)
fig.text(0.065, 0.955, "New or duplicate? Real capture-card recordings, frame by frame", fontsize=22, color=TEXT)
fig.text(0.065, 0.882,
         "Each bar is one captured frame at 60 Hz; its height is the change from the previous frame (log scale).\n"
         f"A frame is new when it clears the dashed line: {Cadence.noiseMargin}× the noise floor "
         f"(25th percentile of the last {Cadence.noiseFloorWindow} frames) + {Cadence.exactRepeatThreshold:.0f}.",
         fontsize=13, color=MUTED, linespacing=1.6)
handles = [Patch(color=REAL, label="New frame"), Patch(color=DUPLICATE, label="Duplicate"),
           Line2D([], [], marker="D", ls="", ms=8, color=RESERVE, label="Exact repeat from the card"),
           Line2D([], [], color=TEXT, ls=(0, (4, 3)), alpha=0.75, label="New-frame threshold")]
fig.legend(handles=handles, loc="upper left", bbox_to_anchor=(0.06, 0.86), ncol=4, frameon=False, fontsize=12.5,
           handlelength=1.4, columnspacing=2.2, labelcolor=TEXT)

panel(a, "game-30fps.txt", 1000, 60, (40, 9000), "Game at 30 fps: new and duplicate alternate",
      "game-30fps.txt, 1 s out of 7,097 frames (2 min). The classifier holds 30 fps mode on 95% of the recording.")
panel(b, "game-card-repeats.txt", 4422, 60, (40, 4000), "Capture card repeats a frame, then skips one",
      "game-card-repeats.txt, 1 s out of 10,800 frames (3 min). Slow scene, so new frames sit closer to the noise floor.",
      annotate=[(4432, 50, "Card resends the same frame (change = 0)", 4424.5, 1900),
                (4434, 360, "Then drops a duplicate: two new frames in a row", 4441, 1900)])
fig.savefig(ASSETS / "cadence.png", facecolor=BG)
