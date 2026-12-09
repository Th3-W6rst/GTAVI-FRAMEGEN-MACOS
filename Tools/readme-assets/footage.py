"""Describes where the README footage comes from, for the captions: the synthetic scene or a real clip.

Reads stats.json from the interpolation demo's output directory. README_SOURCE_CAPTION (build.sh --caption)
replaces the default description of a clip.
"""
import json
import os
from pathlib import Path

CREDIT = "GTA VI © Rockstar Games"


def load(demo_dir):
    return json.loads((Path(demo_dir) / "stats.json").read_text())


def is_clip(stats):
    return stats["mode"] != "synthetic"


def source(stats):
    """One sentence, without a final period, saying what the footage is."""
    if os.environ.get("README_SOURCE_CAPTION"):
        return os.environ["README_SOURCE_CAPTION"]
    if stats["mode"] == "clip60":
        return "Real GTA VI gameplay, captured from a PS5 through the capture card"
    if stats["mode"] == "clip30":
        return "Real GTA VI footage, from a 30 fps video"
    return "Synthetic scene from Tools/interpolation-demo"


def show_timing(stats):
    """False when build.sh ran with --no-timing on a clip: a busy Mac inflates the time, so it is left out."""
    return not (is_clip(stats) and os.environ.get("README_NO_TIMING"))


def per_frame(stats):
    """Mean interpolation time. For a clip, as measured in the run that made the frames; for the synthetic scene,
    the reference measurement quoted in the README, so the committed images do not change with every run."""
    return "%.1f ms" % stats["mean_ms"] if is_clip(stats) else "11.3 ms"
