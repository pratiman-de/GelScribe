"""File > Add Overlay... and the Gels list's button: two gray gels of the same size made into one color gel, red and green."""
from __future__ import annotations

from typing import Optional

from PySide6.QtCore import Qt
from PySide6.QtWidgets import QComboBox, QDialog, QGridLayout, QHBoxLayout, QLabel, QPushButton, QVBoxLayout, QWidget

from .editors import label
from .workspace import OverlayChoice, Workspace

TEXT = ("Two gray scans of one membrane as one color gel: the red scan's levels in red, the green scan's in green. "
        "It lines up with the red scan and goes at the bottom.")


class AddOverlayDialog(QDialog):
    """Red and Green pickers over the gels an overlay can be made from, starting at the defaults (Workspace.overlay_defaults).
    Add is off while the choice is invalid, with the reason in one line. choice() is the places picked."""

    def __init__(self, parent: Optional[QWidget], ws: Workspace):
        super().__init__(parent)
        self.ws = ws
        self.setWindowTitle("Add Overlay")
        self.setWindowFlag(Qt.WindowType.WindowContextHelpButtonHint, False)
        self.setModal(True)
        gels = ws.overlay_candidates
        start = ws.default_overlay_choice() or OverlayChoice(-1, -1)
        v = QVBoxLayout(self)
        v.setContentsMargins(20, 20, 20, 20)
        v.setSpacing(12)
        head = QLabel("Add Overlay")
        head.setObjectName("msgHeading")
        v.addWidget(head)
        v.addWidget(label(TEXT, "caption"))
        grid = QGridLayout()
        grid.setHorizontalSpacing(10)
        grid.setVerticalSpacing(8)
        self.pickers: dict[str, QComboBox] = {}
        for row, (title, place) in enumerate((("Red", start.red), ("Green", start.green))):
            box = QComboBox()
            for g in gels:
                box.addItem(g.title, g.place)
            box.setCurrentIndex(max(0, box.findData(place)))
            box.setMinimumWidth(240)
            box.currentIndexChanged.connect(self._changed)
            self.pickers[title.lower()] = box
            grid.addWidget(QLabel(title), row, 0)
            grid.addWidget(box, row, 1)
        v.addLayout(grid)
        self.why = label("", "warn")
        v.addWidget(self.why)
        bar = QHBoxLayout()
        bar.setSpacing(8)
        bar.addStretch(1)
        self.cancel = QPushButton("Cancel")
        self.add = QPushButton("Add")
        for b, primary in ((self.cancel, False), (self.add, True)):
            b.setProperty("dialog", True)
            b.setProperty("primary", primary)
            b.setAutoDefault(False)
            bar.addWidget(b)
        self.add.setDefault(True)
        self.cancel.clicked.connect(self.reject)
        self.add.clicked.connect(self.accept)
        v.addLayout(bar)
        self._changed()

    def choice(self) -> OverlayChoice:
        r, g = self.pickers["red"].currentData(), self.pickers["green"].currentData()
        return OverlayChoice(-1 if r is None else r, -1 if g is None else g)

    def problem(self) -> Optional[str]:
        return self.ws.overlay_problem(self.choice())

    def _changed(self, *_):
        why = self.problem()
        self.why.setText(why or "")
        self.why.setVisible(bool(why))
        self.add.setEnabled(why is None)
