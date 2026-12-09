"""Repository paths shared by the README asset scripts, computed from this file's location.

README_ASSETS_DIR overrides where the images are written (build.sh --out), so a trial run leaves docs/assets alone.
"""
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ASSETS = Path(os.environ.get("README_ASSETS_DIR") or ROOT / "docs" / "assets")
RECORDINGS = ROOT / "Tests" / "data"
