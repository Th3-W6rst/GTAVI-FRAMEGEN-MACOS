"""Repository paths shared by the README asset scripts, computed from this file's location."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "docs" / "assets"
RECORDINGS = ROOT / "Tests" / "data"
