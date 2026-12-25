"""The finished figure that comes with the app, for trying things on. Its scan is invented (the Mac app has the same one, made by
mac/Tools/make-example-project.sh). Every use is a new untitled project of its own: the one in the app is only read."""
from __future__ import annotations

import sys
from pathlib import Path

from ..core.package import GelPackage

NOTE = "This example is a copy: change anything you like."


def package() -> GelPackage:
    here = Path(__file__).parent / "resources"
    if hasattr(sys, "_MEIPASS"):   # the built program
        here = Path(sys._MEIPASS, "gelscribe", "app", "resources")
    return GelPackage.read(here / "Example.gelscribe")
