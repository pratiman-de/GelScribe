"""The inspector's Measure tab: the settings the numbers are taken with, the table of boxes, and where the numbers go (CSV, clipboard).
The table updates its rows in place while a box is dragged; the rows are made again only when the number of boxes changes."""
from __future__ import annotations

from pathlib import Path
from typing import Optional

from PySide6.QtCore import Qt
from PySide6.QtGui import QMouseEvent
from PySide6.QtWidgets import (QApplication, QComboBox, QFileDialog, QFrame, QHBoxLayout, QLabel, QLineEdit, QMenu, QSpinBox,
                               QVBoxLayout, QWidget)

from ..core import ops
from . import dialogs, keys, theme
from .editors import button, label
from .inspector import Panel, Segmented, clear_layout, hrow, section, section_help, set_idle
from .measure import whole
from .workspace import Workspace

REL_WIDTH = 42   # "control" and "12.34"


def cut(text: str) -> str:
    """A box's name in a menu, which is as wide as its longest."""
    return text if len(text) <= 22 else text[:21] + "…"


PROPOSAL_TIP = "Proposed by the band finder. Check it on the gel, then confirm."
MODEL_TIP = "Outlined by Apple's model. Check it on the gel, then confirm."   # a project made on the Mac may have such a box


class BoxRow(QFrame):
    """One box: its number (dashed while it is a proposal), a name, its lane and sample, its signal, that over the loading control, and a
    delete button. A click on the row selects the box on the canvas."""

    def __init__(self, ws: Workspace, index: int):
        super().__init__()
        self.ws, self.index = ws, index
        self.setObjectName("boxrow")
        self._selected = False
        r = QHBoxLayout(self)
        r.setContentsMargins(4, 2, 4, 2)
        r.setSpacing(5)
        self.number = QLabel()
        self.number.setFixedSize(24, 18)
        self.number.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.name = QLineEdit()
        self.name.setPlaceholderText("name")
        self.name.setMinimumWidth(40)
        self.name.editingFinished.connect(self._named)
        self.lane = label("", "caption")
        self.lane.setFixedWidth(30)
        self.lane.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.signal = QLabel()
        self.signal.setFixedWidth(66)
        self.signal.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.relative = label("", "caption")
        self.relative.setFixedWidth(REL_WIDTH)
        self.relative.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.warning = QLabel("⚠")
        self.warning.setStyleSheet(f"color: {theme.C['warn']};")
        self.warning.setFixedWidth(14)
        self.delete = button("✕", lambda: ws.delete_box(self.index), "link", "Delete this box")
        self.delete.setFixedWidth(16)
        for w in (self.number, self.name, self.lane, self.signal, self.relative, self.warning, self.delete):
            r.addWidget(w, 1 if w is self.name else 0)

    def _named(self):
        boxes = self.ws.project.measure.boxes
        if self.index < len(boxes) and self.name.text() != (boxes[self.index].name or ""):
            self.ws.set_box_name(self.index, self.name.text())

    def show_box(self, number: int, source: Optional[str], name: Optional[str], lane: str, signal: str, relative: Optional[str],
                 saturated: int, selected: bool, lane_width: int = 30):
        self.number.setText(str(number))
        if source is not None:
            self.number.setStyleSheet("font-weight: 700; border: 1px dashed #e6c84a; border-radius: 5px;")
            self.number.setToolTip(MODEL_TIP if source == "model" else PROPOSAL_TIP)
        else:
            self.number.setStyleSheet("font-weight: 700;")
            self.number.setToolTip("")
        set_idle(self.name, name or "")
        self.name.setToolTip(name or "")
        wide = lane_width > 30   # with the samples in it
        self.lane.setFixedWidth(lane_width)
        self.lane.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter if wide else Qt.AlignmentFlag.AlignCenter)
        self.lane.setWordWrap(False)
        self.lane.setText(self.lane.fontMetrics().elidedText(lane, Qt.TextElideMode.ElideRight, lane_width))
        self.lane.setToolTip(lane if wide else "")
        self.signal.setText(signal)
        self.relative.setVisible(relative is not None)
        self.relative.setText(relative or "")
        self.warning.setVisible(saturated > 0)
        self.warning.setToolTip("" if saturated <= 0 else
                                ("1 pixel is at the end of the scale. The real signal is larger than this." if saturated == 1 else
                                 f"{saturated} pixels are at the end of the scale. The real signal is larger than this."))
        if selected != self._selected:   # (a style set again on every refresh would be polished again on every drag step)
            self._selected = selected
            self.setStyleSheet("QFrame#boxrow { background: rgba(128, 128, 128, 46); border-radius: 7px; }" if selected else "")

    def mousePressEvent(self, e: QMouseEvent):
        if e.button() == Qt.MouseButton.LeftButton:
            self.ws.select_box(self.index)
        super().mousePressEvent(e)

    def contextMenuEvent(self, e):
        boxes = self.ws.project.measure.boxes
        if self.index >= len(boxes):
            return
        m = QMenu(self)
        if boxes[self.index].source is not None:
            m.addAction("Confirm Box", lambda: self.ws.confirm_boxes(only=self.index))
        on = boxes[self.index].is_loading
        m.addAction("Take Out of Loading Control" if on else "Add to Loading Control", lambda: self.ws.set_loading(self.index, not on))
        m.addAction("Delete Box", lambda: self.ws.delete_box(self.index))
        m.exec(e.globalPos())


class MeasurePanel(Panel):
    def __init__(self, ws: Workspace):
        super().__init__(ws)
        self.add(section_help("Measure",
                              "Click a band to box it, or drag to draw a box. The signal is the sum over the box of each pixel minus the background.",
                              "A dashed box is a proposal. Check it on the gel, then confirm it."))
        self.hint = QLabel("Click a band, or drag a box around it")
        self.hint.setStyleSheet(f"color: {theme.ACCENT}; font-weight: 600;")
        self.hint.setWordWrap(True)
        self.add(self.hint)
        self.switch = button("Measure Bands", lambda: ws.set_tool("measure"), "primary")
        self.add(hrow(self.switch, "stretch"))
        self.note = label("", "warn")
        self.add(self.note)
        self.gap()

        self.add(section_help("Background", "What is taken off every pixel in a box.",
                              "Border: the median of a thin border all the way round the box. Right for most bands.",
                              "Above and below: the average right above and right below the box. For a band in a smeared lane, where the border also "
                              "sees the clean gel beside the lane.",
                              "None: nothing is taken off."))
        self.background = Segmented([("border", "Border"), ("above_below", "Above and below"), ("none", "None")])
        self.background.setToolTip("What is taken off every pixel in a box: the median of a thin border around the box, the average right above and "
                                   "below it (for smeared lanes), or nothing.")
        self.background.chosen.connect(ws.set_box_background)
        self.add(self.background)
        self.border_title = label("Border width", "caption")
        self.border = QSpinBox()
        self.border.setRange(1, 20)
        self.border.setSuffix(" px")
        self.border.valueChanged.connect(lambda v: ws.set_box_border(v))
        self.border_row = hrow(self.border_title, "stretch", self.border)
        self.add(self.border_row)
        self.gap()

        self.add(section("Bands"))
        self.empty = label("No boxes yet.", "caption")
        self.add(self.empty)
        self.table = QWidget()
        tv = QVBoxLayout(self.table)
        tv.setContentsMargins(0, 0, 0, 0)
        tv.setSpacing(2)
        self.header = QWidget()
        hh = QHBoxLayout(self.header)
        hh.setContentsMargins(4, 0, 4, 0)
        hh.setSpacing(5)
        self.head_cells = {}
        for key, text, width in (("#", "#", 24), ("name", "Name", 0), ("lane", "Lane", 30), ("signal", "Signal", 66),
                                 ("rel", "Rel.", REL_WIDTH), ("end", "", 32)):
            c = label(text, "caption")
            if width:
                c.setFixedWidth(width)
            c.setAlignment(Qt.AlignmentFlag.AlignRight if key in ("signal", "rel") else
                           Qt.AlignmentFlag.AlignCenter if key in ("#", "lane") else Qt.AlignmentFlag.AlignLeft)
            hh.addWidget(c, 1 if key == "name" else 0)
            self.head_cells[key] = c
        tv.addWidget(self.header)
        self.rows_layout = QVBoxLayout()
        self.rows_layout.setSpacing(2)
        tv.addLayout(self.rows_layout)
        self.add(self.table)
        self.loading = QComboBox()
        self.loading.setToolTip("Pick any box of the loading control. The boxes with its name, or in its row, go with it. Every other "
                                "signal is then divided by the control in its lane. Right-click a box to add it or take it out.")
        self.loading.currentIndexChanged.connect(self._loading_chosen)
        self.loading_row = hrow(label("Loading control", "caption"), "stretch", self.loading)
        self.add(self.loading_row)
        self.reference = QComboBox()
        self.reference.currentIndexChanged.connect(self._reference_chosen)
        self.reference_row = hrow(label("Relative to", "caption"), "stretch", self.reference)
        self.add(self.reference_row)
        self.proposals = label("Dashed boxes are proposals. Check each on the gel, then confirm.", "warn")
        self.confirm = button("Confirm all", ws.confirm_boxes)
        self.proposal_row = QWidget()
        pr = QVBoxLayout(self.proposal_row)
        pr.setContentsMargins(0, 0, 0, 0)
        pr.setSpacing(4)
        pr.addWidget(self.proposals)
        pr.addWidget(hrow(self.confirm, "stretch"))
        self.add(self.proposal_row)
        self.export = button("Export CSV…", self.export_csv)
        self.copy = button("Copy", self.copy_table, tip="Copies the table with tabs between the cells, to paste into a spreadsheet")
        self.clear = button("Clear All", ws.clear_boxes)
        self.add(hrow(self.export, self.copy, "stretch", self.clear))
        self.warnings = QVBoxLayout()
        self.warnings.setSpacing(4)
        self.add(self.warnings)
        self.box.addStretch(1)
        self._row_count = None
        self._rows: list[BoxRow] = []
        self._ref_sig = None
        self._warn_sig = None

    # ------------------------------------------------------------------------------------------------ actions

    def export_csv(self):
        ws = self.ws
        win = self.window()
        ctl = getattr(win, "ctl", None)
        start = Path(ctl.last_export_dir() if ctl is not None else Path.home()) / ws.measurements_file_name
        path, _ = QFileDialog.getSaveFileName(self, "Export CSV", str(start), "CSV (*.csv)")
        if not path:
            return
        try:
            ws.export_measurements_csv_to(path)
        except OSError as e:
            dialogs.warn(self, f"Can't save the file\n\n{e}")
            return
        ws.say_done(f"Exported {Path(path).name}", [path])
        if ctl is not None:
            ctl.set_last_export_dir(Path(path).parent)

    def copy_table(self):
        QApplication.clipboard().setText(self.ws.measurements_tsv())
        self.ws.say_done("Copied measurements")

    def _loading_chosen(self, i: int):
        if self._ref_sig is not None:
            self.ws.set_loading_control(None if i <= 0 else i - 1)

    def _reference_chosen(self, i: int):
        if self._ref_sig is not None:   # not while the list is being filled
            self.ws.measure_reference = None if i <= 0 else i - 1
            self.refresh()

    # ------------------------------------------------------------------------------------------------ refresh

    def refresh(self):
        ws, p = self.ws, self.ws.project
        boxes = p.measure.boxes
        on = ws.tool == "measure"
        self.hint.setVisible(on)
        self.switch.setVisible(not on)
        k = keys.store().shown("tool:measure")
        self.switch.setToolTip(f"Switches to the Measure tool ({k})" if k else "Switches to the Measure tool")
        self.note.setText(ws.measure_note or "")
        self.note.setVisible(bool(ws.measure_note))

        self.background.set(p.measure.background)
        self.border_row.setVisible(p.measure.background != "none")
        if self.border.value() != p.measure.border and not self.border.hasFocus():
            self.border.blockSignals(True)
            self.border.setValue(p.measure.border)
            self.border.blockSignals(False)

        if ws.measure_reference is not None and ws.measure_reference >= len(boxes):
            ws.measure_reference = None   # the reference box is gone (an undo)
        measured = ws.measured_boxes
        ref = ws.measure_reference
        loading = any(b.is_loading for b in boxes)
        rows = [m for m in measured if m is not None]
        # what the last column is made of: each signal over its lane's loading control where there is one, else the signals themselves
        values = {i: v for i, (_control, v) in ops.normalized(p, rows).items()} if loading else {m.index: m.signal for m in rows}
        base = values.get(ref) if ref is not None else None
        samples = {m.index: ops.sample_name(p, m.lane) for m in rows if m.lane is not None}
        # the sample beside the lane number takes its room from the name's column; without samples the columns are as they were
        lane_width = 30 if not any(samples.values()) else (48 if loading or base is not None else 80)
        gels = bool(p.strips)

        self.empty.setVisible(not boxes)
        self.table.setVisible(bool(boxes))
        self.reference_row.setVisible(bool(boxes))
        self.loading_row.setVisible(bool(boxes))
        self.proposal_row.setVisible(any(b.source is not None for b in boxes))
        for w in (self.export, self.copy, self.clear):
            w.setEnabled(bool(boxes))
        self.head_cells["lane"].setText("G·L" if gels else "Lane")
        self.head_cells["lane"].setToolTip("Gel and lane" if gels else "Lane")
        self.head_cells["lane"].setFixedWidth(lane_width)
        self.head_cells["lane"].setAlignment(Qt.AlignmentFlag.AlignCenter if lane_width == 30 else Qt.AlignmentFlag.AlignLeft)
        self.head_cells["rel"].setText("Norm." if loading else "Rel.")
        self.head_cells["rel"].setToolTip("Signal divided by the loading control in the same lane" if loading else "")
        self.head_cells["rel"].setVisible(loading or base is not None)
        what = "normalized value divided by this box's" if loading else "signal divided by this box's signal"
        self.reference.setToolTip(f"Shows every {what}. Only here: it is not saved and not in the CSV.")

        if self._row_count != len(boxes):
            self._row_count = len(boxes)
            clear_layout(self.rows_layout)
            self._rows = [BoxRow(ws, i) for i in range(len(boxes))]
            for row in self._rows:
                self.rows_layout.addWidget(row)
        sel = ws.selected_box()
        for i, (b, row) in enumerate(zip(boxes, self._rows)):
            m = measured[i]
            lane = "–" if m is None or m.lane is None else str(m.lane)
            if gels:
                lane = f"{p.position_of(b.strip) + 1}·{lane}"
            if samples.get(i):
                lane += f" · {samples[i]}"
            rel, v = None, values.get(i)
            if b.is_loading:
                rel = "control"
            elif loading or base is not None:
                rel = "–" if v is None or base == 0 else f"{v / base:.2f}" if base is not None else f"{v:.3f}" if abs(v) < 0.1 else f"{v:.2f}"
            row.show_box(i + 1, b.source, b.name, lane, whole(m.signal) if m is not None else "–", rel,
                         m.saturated if m is not None else 0, sel == i, lane_width)

        sig = tuple(f"{i + 1}  {cut(b.name)}" if b.name else str(i + 1) for i, b in enumerate(boxes))
        picked = (next((i + 1 for i, b in enumerate(boxes) if b.is_loading), 0), 0 if ref is None else ref + 1)
        if sig != self._ref_sig or picked != (self.loading.currentIndex(), self.reference.currentIndex()):
            self._ref_sig = None
            for menu, at in zip((self.loading, self.reference), picked):
                menu.clear()
                menu.addItem("None")
                menu.addItems(list(sig))
                menu.setCurrentIndex(at)
            self._ref_sig = sig

        warn = tuple(ws.measure_warnings)
        if warn != self._warn_sig:
            self._warn_sig = warn
            clear_layout(self.warnings)
            for w in warn:
                self.warnings.addWidget(label(w, "warn"))
