"""What the app tests of several figures share: made-up scans, a labeled figure, and a window with figures in it."""
import copy
import io

import numpy as np
from PIL import Image

from PySide6.QtCore import QPoint, Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from test_app import NO, close, settle, show   # noqa: F401 (for the tests)

from gelscribe.app import settings
from gelscribe.app.main import Controller
from gelscribe.core import ops
from gelscribe.core.figures import FigureSet
from gelscribe.core.model import Ladder, LadderBand
from gelscribe.core.package import GelPackage


def scan(seed: int, width: int = 240, height: int = 160, mode: str = "L") -> bytes:
    """A gray PNG with four dark lanes and bands on light; seed moves the bands."""
    y, x = np.mgrid[0:height, 0:width].astype(float)
    v = 225 - seed * 6 + (x * 5 + y * 3) % 9
    for l in range(1, 5):
        for r in (40 + seed * 4, 106):
            v -= 150 * np.exp(-((y - r) / 4) ** 2 / 2) * (np.abs(x - 48 * l) < 18)
    im = Image.fromarray(np.clip(v, 0, 255).astype(np.uint8))
    buf = io.BytesIO()
    im.convert(mode).save(buf, "PNG")
    return buf.getvalue()


def figure(*seeds: int, side_by_side: bool = False) -> GelPackage:
    """Four lanes with labels, a title and a ladder; one gel per seed."""
    pkg = GelPackage.create(scan(seeds[0]), f"g{seeds[0]}.png")
    for s in seeds[1:]:
        pkg.add_strip(scan(s), f"g{s}.png")
    p = pkg.project
    if side_by_side:
        ops.set_arrangement(p, "side_by_side")
    ops.set_dividers(p, [72, 120, 168], 240, 160)
    if side_by_side:
        for g in p.strips:
            g.lanes = copy.deepcopy(p.lanes)
    p.title = "Blot"
    ops.apply_quick_labels(p, "a|b|c|d")
    p.ladder = Ladder(unit="kDa")
    p.ladder.sizes = [250, 130, 70, 25, 10]
    return pkg


class Bench:
    """A window on some figures, the first one chosen, with the Select tool."""

    def __init__(self, app, *figures: GelPackage):
        settings().clear()
        figs = FigureSet.of(figures[0])
        for f in figures[1:]:
            figs.add_figure(f)
        self.w = show(Controller(app), figs)
        self.w.activateWindow()
        QTest.qWaitForWindowActive(self.w, 1000)
        self.ws, self.canvas = self.w.ws, self.w.canvas
        self.ws.recent_names = []
        self.ws.select_figure(1)
        self.ws.set_tool("select")
        self.canvas.fit()
        settle()
        self.ws.undo.clear()

    def at(self, x: float, y: float, gel=None) -> QPoint:
        """Where pixel (x, y) of a gel is on the canvas."""
        q = self.ws.shown_stack.piece(gel)
        p = self.canvas.px_view(*q.to_figure(x, y))
        return QPoint(round(p.x()), round(p.y()))

    def full(self, x: float, y: float) -> QPoint:
        """The same in the crop and straighten tools, which show the whole image."""
        p = self.canvas.to_view(x, y)
        return QPoint(round(p.x()), round(p.y()))

    def label(self, kind: str, *n: int) -> QPoint:
        """The middle of a label of the figure."""
        l = self.ws.shown_layout
        t = next(t for t in l.texts if t.role is not None and t.role.kind == kind and (t.role.a, t.role.b)[:len(n)] == n)
        r = self.canvas._text_view(t)
        return r.center().toPoint()

    def down(self, p: QPoint):
        QTest.mousePress(self.canvas, Qt.MouseButton.LeftButton, NO, p)

    def move(self, p: QPoint):
        QTest.mouseMove(self.canvas, p)

    def up(self, p: QPoint):
        QTest.mouseRelease(self.canvas, Qt.MouseButton.LeftButton, NO, p)
        settle()

    def click(self, p: QPoint):
        self.down(p)
        self.up(p)

    def key(self, k, mod=NO):
        QTest.keyClick(self.canvas, k, mod)
        settle()

    @property
    def editor(self):
        settle()
        return QApplication.activePopupWidget()

    def write(self, text: str):
        """Replaces what is in the open editor."""
        f = self.editor.field
        f.selectAll()
        QTest.keyClicks(f, text)

    def tick(self, size, y: float, gel=None) -> LadderBand:
        b = LadderBand(y=y, size=size, strip=gel)
        self.ws.edit("setup", lambda p: p.ladder.bands.append(b))
        settle()
        return b

    @property
    def steps(self) -> int:
        return self.ws.undo.index()

    def close(self):
        close(self.w)
