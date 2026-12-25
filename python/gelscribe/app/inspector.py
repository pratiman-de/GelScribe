"""The inspector on the right: lanes and labels, ladder, names, measuring, figure (figure_panel.py) and export. Panels update their values in place,
and never overwrite a field you're typing in."""
from __future__ import annotations

import math
from typing import Callable, Optional

from PySide6.QtCore import QMimeData, QPoint, QPointF, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QDrag, QFontDatabase, QIntValidator, QPainter, QPainterPath, QPen
from PySide6.QtWidgets import (QCheckBox, QComboBox, QDoubleSpinBox, QFrame, QGridLayout,
                               QHBoxLayout, QInputDialog, QLabel, QLineEdit, QMenu, QPlainTextEdit,
                               QScrollArea, QSizePolicy, QSlider, QSpinBox, QStyle, QToolButton, QVBoxLayout, QWidget)

from ..core import labels as ql
from ..core import ladders as lib
from ..core.image import ImageError
from ..core.model import TEXT_KINDS, format_size
from . import icons, theme
from .editors import (ElidedButton, FitDoubleSpinBox, HelpButton, SizeStepper, button, differs, fit_width, label, parse_band_size,
                      text_width)
from .workspace import Workspace

#: id, the name under its icon, what is in it (shown when the pointer rests on it), icon (Lanes has the Lane tool's own: the tool opens
#: this tab). In the order a figure is made: the image first, then what goes on it.
TABS = [("figure", "Figure", "Gels, contrast, crop, rotate, size, font", "sliders"), ("labels", "Lanes", "Lanes, lane labels, groups, title", "lanes"),
        ("ladder", "Ladder", "Ladder sizes and ticks", "ladder"), ("names", "Names", "Names beside the bands", "names"),
        ("measure", "Measure", "Boxes around bands, and their signal", "measure"), ("export", "Export", "PDF, TIFF, PNG, SVG", "export")]


def section(title: str) -> QLabel:
    return label(title.upper(), "section")


def section_help(title: str, *text: str) -> QWidget:
    """A section's title with the longer explanation, a paragraph for each text, behind a "?" at its right."""
    b = HelpButton(title)
    b.text = list(text)
    return hrow(section(title), "stretch", b)


class FoldingSection(QWidget):
    """A section that is seldom needed: closed at first, and as the user left it from then on."""
    folded = Signal()   # opened or closed: how wide the tab must be can change

    def __init__(self, title: str, key: str, settings, *text: str):
        super().__init__()
        self.key, self.settings = "openSection/" + key, settings
        v = QVBoxLayout(self)
        v.setContentsMargins(0, 0, 0, 0)
        v.setSpacing(8)
        self.head = button(title.upper(), self.toggle, "fold")
        self.head.setAccessibleName(title)
        self.head.setLayoutDirection(Qt.LayoutDirection.RightToLeft)   # the arrow after the title
        self.head.setIconSize(QSize(10, 10))
        self.help = HelpButton(title)
        self.help.text = list(text)
        v.addWidget(hrow(self.head, "stretch", self.help))
        self.content = QWidget()
        self.inside = QVBoxLayout(self.content)
        self.inside.setContentsMargins(0, 0, 0, 0)
        self.inside.setSpacing(8)
        v.addWidget(self.content)
        self.is_open = str(settings.value(self.key, "false")).lower() == "true"
        self.show_state()

    def add(self, *widgets) -> None:
        for w in widgets:
            self.inside.addWidget(w)

    def toggle(self) -> None:
        self.set_open(not self.is_open)

    def set_open(self, on: bool) -> None:
        if on != self.is_open:
            self.is_open = on
            self.settings.setValue(self.key, on)
            self.show_state()
            self.folded.emit()

    def show_state(self) -> None:
        self.head.setIcon(icons.icon("chevron_down" if self.is_open else "chevron_right"))
        self.head.setAccessibleDescription("Open" if self.is_open else "Closed")
        self.content.setVisible(self.is_open)
        self.help.setVisible(self.is_open and bool(self.help.text))


def hrow(*widgets, grow: Optional[int] = None, spacing: int = 6) -> QWidget:
    """Widgets side by side; \"stretch\" is a gap that takes the spare room, or the widget at index `grow` takes it."""
    w = QWidget()
    r = QHBoxLayout(w)
    r.setContentsMargins(0, 0, 0, 0)
    r.setSpacing(spacing)
    for i, x in enumerate(widgets):
        if x == "stretch":
            r.addStretch(1)
        elif isinstance(x, QWidget):
            r.addWidget(x, 1 if i == grow else 0)
    return w


def set_idle(field, text: str):
    """Sets a field's text unless the user is typing in it."""
    if field.hasFocus():
        return
    if isinstance(field, QPlainTextEdit):
        if field.toPlainText() != text:
            field.setPlainText(text)
    elif field.text() != text:
        field.setText(text)


def breakable(text: str) -> str:
    """Long unbroken runs (a SHA-256) get invisible break points, so they wrap instead of widening the panel."""
    import re
    return re.sub(r"(\S{24,})", lambda m: "\u200b".join(m.group(1)[i:i + 8] for i in range(0, len(m.group(1)), 8)), text)


def narrow(combo: QComboBox) -> QComboBox:
    """A drop-down that doesn't make the panel as wide as its longest item."""
    combo.setSizeAdjustPolicy(QComboBox.SizeAdjustPolicy.AdjustToMinimumContentsLengthWithIcon)
    combo.setMinimumContentsLength(14)
    return combo


def clear_layout(lay):
    """Empties a layout. A widget that is only scheduled for deletion stays on screen, where it was last laid out, until the
    event loop gets to it, so it is taken off its parent at once. Hidden first: one added a moment ago is still waiting to be shown,
    and without a parent it would come up as a window of its own (and close the editor over the canvas)."""
    while lay.count():
        it = lay.takeAt(0)
        w = it.widget()
        if w is not None:
            w.hide()
            w.setParent(None)
            w.deleteLater()
        elif it.layout() is not None:
            clear_layout(it.layout())


class Segmented(QWidget):
    """A row of buttons where one is chosen."""
    chosen = Signal(str)

    def __init__(self, items: list[tuple[str, str]]):
        super().__init__()
        r = QHBoxLayout(self)
        r.setContentsMargins(0, 0, 0, 0)
        r.setSpacing(2)
        self.buttons = {}
        for key, title in items:
            b = button(title, lambda _=False, k=key: self.chosen.emit(k))
            b.setCheckable(True)
            self.buttons[key] = b
            r.addWidget(b)

    def set(self, key: str):
        for k, b in self.buttons.items():
            b.setChecked(k == key)


class DragSlider(QWidget):
    """A float slider whose drag is one undo step: change(v, live) while dragging, then end()."""

    def __init__(self, title: str, lo: float, hi: float, step: float, fmt: str,
                 change: Callable[[float, bool], None], end: Callable[[], None]):
        super().__init__()
        self.lo, self.hi, self.step, self.fmt = lo, hi, step, fmt
        self.change, self.end = change, end
        r = QHBoxLayout(self)
        r.setContentsMargins(0, 0, 0, 0)
        self.title = QLabel(title)
        fit_width(self.title, title, floor=78, chrome=0)
        self.slider = QSlider(Qt.Orientation.Horizontal)
        self.slider.setRange(0, max(1, int(round((hi - lo) / step))))
        self.value_label = label("", "caption")
        fit_width(self.value_label, fmt % lo, fmt % hi, fmt % (lo + (hi - lo) / 3), floor=60, chrome=4)
        self.value_label.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        r.addWidget(self.title)
        r.addWidget(self.slider, 1)
        r.addWidget(self.value_label)
        self._setting = False
        self.slider.valueChanged.connect(self._moved)
        self.slider.sliderReleased.connect(self.end)

    def _moved(self, i):
        if self._setting:
            return
        v = self.lo + i * self.step
        self.change(v, self.slider.isSliderDown())

    def set(self, v: float, text: Optional[str] = None):
        self._setting = True
        if not self.slider.isSliderDown():
            self.slider.setValue(int(round((min(max(v, self.lo), self.hi) - self.lo) / self.step)))
        self._setting = False
        self.value_label.setText(text if text is not None else self.fmt % v)


class Histogram(QWidget):
    """The gel's histogram on the file's value axis, with the current mapping drawn over it like ImageJ's."""

    def __init__(self):
        super().__init__()
        self.setFixedHeight(72)
        self.counts, self.values, self.axis, self.display, self.scale = [], (0, 1), (0, 1), None, None

    def set(self, counts, values, axis, display, scale):
        self.counts, self.values, self.axis, self.display, self.scale = list(counts), values, axis, display, scale
        self.update()

    def paintEvent(self, _e):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        r = QRectF(self.rect())
        path = QPainterPath()
        path.addRoundedRect(r, 6, 6)
        p.fillPath(path, QColor(*theme.C["hist_well"]))
        if not self.counts or self.display is None:
            return
        p.setClipPath(path)
        span = max(self.axis[1] - self.axis[0], 1e-9)
        W, H = r.width(), r.height()

        def x(v):
            return (v - self.axis[0]) / span * W
        top = math.log1p(max(self.counts) or 1)
        step = (self.values[1] - self.values[0]) / max(len(self.counts), 1)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(*theme.C["hist_bars"]))
        for i, c in enumerate(self.counts):
            if c <= 0:
                continue
            x0, x1 = x(self.values[0] + i * step), x(self.values[0] + (i + 1) * step)
            h = math.log1p(c) / top * H
            p.drawRect(QRectF(x0, H - h, max(1.0, x1 - x0), h))
        d, s = self.display, self.scale
        pts = []
        for k in range(97):
            v = self.axis[0] + span * k / 96
            g = (s.gray(v) - d.black) / max(d.white - d.black, 1e-9)
            g = min(1.0, max(0.0, g))
            if d.gamma != 1:
                g = g ** (1 / d.gamma)
            if d.invert:
                g = 1 - g
            pts.append(QPointF(x(v), (1 - g) * H))
        p.setPen(QPen(QColor(61, 123, 246), 1.5))
        for a, b in zip(pts, pts[1:]):
            p.drawLine(a, b)


class Panel(QWidget):
    def __init__(self, ws: Workspace):
        super().__init__()
        self.ws = ws
        self.box = QVBoxLayout(self)
        self.box.setContentsMargins(16, 14, 16, 16)
        self.box.setSpacing(8)

    def add(self, *ws_):
        for w in ws_:
            if isinstance(w, QWidget):
                self.box.addWidget(w)
            else:
                self.box.addLayout(w)

    def gap(self, h: int = 10):
        self.box.addSpacing(h)

    def refresh(self):
        pass


# ---------------------------------------------------------------------------------------------------- lanes and labels


class AngleSpin(FitDoubleSpinBox):
    """Degrees, typed: 45, not 45.0."""
    samples = ("-360.5°",)

    def textFromValue(self, v: float) -> str:
        return f"{v:g}"


class LabelsPanel(Panel):
    def __init__(self, ws: Workspace):
        super().__init__(ws)
        self.add(section("Lanes"))
        self.lane_count = QLabel()
        self.lane_count.setStyleSheet("font-weight: 700; font-size: 15px;")
        self.add(self.lane_count)
        self.outer = QCheckBox("Count the edges as lanes")
        self.outer.toggled.connect(lambda v: ws.set_outer_lanes(v) if v != ws.lane_set.outer_lanes else None)
        self.add(self.outer)
        self.clear = button("Clear dividers", ws.clear_dividers)
        self.lane_tool = button("Lane tool", lambda: ws.set_tool("lanes"))
        self.add(hrow(self.lane_tool, "stretch", self.clear))
        self.lane_number = QLineEdit()
        self.lane_number.setPlaceholderText("auto")
        self.lane_number.setValidator(QIntValidator(1, 999, self.lane_number))
        self.lane_number.setAlignment(Qt.AlignmentFlag.AlignRight)
        self.lane_number.setFixedWidth(56)
        self.lane_number.setToolTip("How many lanes there are, the ladder included. Leave it empty to find them from their spacing.")
        self.lane_number.returnPressed.connect(self._find_lanes)
        self.find_lanes = button("Find Lanes", self._find_lanes,
                                 tip="Fit evenly spaced lanes to the gel and put a divider between each two. Replaces the dividers there are; "
                                     "Ctrl+Z undoes it.")
        self.add(hrow(self.find_lanes, self.lane_number, QLabel("lanes"), "stretch"))
        self.lane_note = label("", "caption")   # what it did
        self.add(self.lane_note)
        self.gap()
        self.add(section_help("Quick labels",
                              "One label per lane, separated by |. The lanes follow as you type, and labels changed anywhere else show up here.",
                              "Braces put lanes under a label: 0{L|P} is 0 over L and P. Braces nest for more rows: WT{0{L|P}|50{L|P}}.",
                              "Row titles go first: µM: … (or Strain, µM: … from the top).",
                              "\\n starts a new line inside a label."))
        self.quick = QPlainTextEdit()
        self.quick.setPlaceholderText("µM: Ladder|0{L|P}|50{L|P}|…")
        self.quick.setFont(QFontDatabase.systemFont(QFontDatabase.SystemFont.FixedFont))
        self.quick.setFixedHeight(74)
        self.quick.textChanged.connect(self._quick_typed)
        self.quick.installEventFilter(self)
        self.add(self.quick)
        self.add(label("L|P labels two lanes, 0{L|P} puts 0 over them.", "caption"))
        self.copy_lanes = button("Copy", lambda: self.window().copy_lane_labels(), tip="Copy these lane labels as one line")
        self.add(hrow(self.copy_lanes, button("Paste", lambda: self.window().paste_lane_labels(),
                                               tip="Paste lane labels copied from another gel"), "stretch"))
        self.warn = label("", "warn")
        self.add(self.warn)
        self.status = label("", "caption")
        self.add(self.status)
        self.angle = AngleSpin()
        self.angle.setRange(-360, 360)
        self.angle.setDecimals(1)
        self.angle.setSingleStep(1)
        self.angle.setSuffix("°")
        self.angle.setButtonSymbols(QDoubleSpinBox.ButtonSymbols.NoButtons)
        self.angle.setToolTip("The angle lane labels stand at, rising to the right: 0° is level, 90° is straight up. Press Enter to apply. Each row "
                              "of group labels has its own angle, below; row titles and band names stay level.")
        self.angle.editingFinished.connect(lambda: ws.set_label_angle(self.angle.value())
                                           if differs(self.angle, ws.project.label_angle) else None)
        self.angle_steps = Segmented([("0", "0°"), ("45", "45°"), ("90", "90°")])
        self.angle_steps.chosen.connect(lambda k: (ws.set_label_angle(float(k)), self.refresh()))   # the chosen one stays lit
        self.add(hrow(QLabel("Angle"), self.angle, "stretch", self.angle_steps))
        self.overlap = label("", "warn")
        self.set_45 = button("Set 45°", lambda: ws.set_label_angle(45))
        self.overlap_row = hrow(self.overlap, self.set_45, grow=0)
        self.add(self.overlap_row)
        self.gap()
        self.add(section_help("Rows, top to bottom",
                              "A group is a label over several lanes, such as a dose or a strain. To make one, drag across the lanes above the gel, "
                              "then type its text. It goes in the row it belongs in: wider groups over narrower ones.",
                              "Add Row makes an empty row, for groups or for one more label per lane. Quick labels shows the same rows as text."))
        self.group_hint = label("Drag across lanes above the gel to put a label over them", "hint")
        self.add(self.group_hint)
        self.rows_box = QVBoxLayout()
        self.rows_box.setSpacing(8)
        self.add(self.rows_box)
        add_row = button("+ Add Row")
        m = QMenu(add_row)
        m.addAction("Group Row (numbers over lanes, e.g. 0 · 125)", lambda: ws.add_row("groups"))
        m.addAction("Lane Labels Row (one per lane, e.g. L · P)", lambda: ws.add_row("lanes"))
        add_row.setMenu(m)
        self.add(hrow(add_row, "stretch"))
        self.gap()
        self.add(section_help("Lane labels", "Drag a label by its number to another lane, or right-click it to move it up or down."))
        self.lanes_grid = QGridLayout()
        self.lanes_grid.setHorizontalSpacing(8)
        self.lanes_grid.setVerticalSpacing(4)
        self.add(self.lanes_grid)
        self.gap()
        self.add(section("Title"))
        self.title = QLineEdit()
        self.title.editingFinished.connect(lambda: ws.set_title(self.title.text()) if self.title.text() != (ws.project.title or "") else None)
        self.add(self.title)
        self.gap()
        self.sizes = FoldingSection("Text size", "textSize", ws.settings)
        self.add(self.sizes)
        self.sizes.add(hrow(QLabel("All text"), "stretch", button("A−", lambda: ws.scale_all_text(-0.5)),
                            button("A+", lambda: ws.scale_all_text(0.5))))
        self.steppers = {}
        for kind, title in TEXT_KINDS:
            st = SizeStepper(ws.project.style.size_for_kind(kind))
            st.changed.connect(lambda v, k=kind: ws.set_kind_size(v, k))
            self.steppers[kind] = st
            self.sizes.add(hrow(QLabel(title), "stretch", st))
        self.sizes.add(label("Click one label on the figure to size just that label.", "caption"))
        self.gap()
        self.reuse_section = FoldingSection(
            "Reuse on another gel", "reuse", ws.settings, "Copies labels, row titles, title, band names, ladder settings and text sizes.",
            "Lane dividers and ladder ticks belong to each image, and so do the names on gels other than the one with the lanes.")
        self.add(self.reuse_section)
        self.reuse = hrow(button("Copy Labels", lambda: self.window().copy_labels()),
                          button("Paste Labels", lambda: self.window().paste_labels(False)), "stretch")
        self.reuse_section.add(self.reuse, label("New gel with these labels: File menu, Ctrl+Shift+N.", "caption"))
        self.box.addStretch(1)
        self._rows_sig = None
        self._lanes_sig = None
        self._lane_fields = []

    def eventFilter(self, obj, e):
        if obj is self.quick and e.type() == e.Type.FocusOut:
            self.ws.finish_quick_labels()
        return False

    def _find_lanes(self):
        """However many are typed, when that is 2 or more."""
        n = self.lane_number.text().strip()
        self.ws.find_lanes(int(n) if n.isdigit() and int(n) >= 2 else None)

    def _quick_typed(self):
        if not self.quick.hasFocus():
            return
        text = self.quick.toPlainText()
        if text == self.ws.quick_labels:
            return
        self.ws.quick_labels = text
        self.ws.quick_labels_typed()

    def refresh(self):
        ws, p = self.ws, self.ws.project
        n = p.lane_count
        side = p.is_side_by_side
        dividers = sum(len(p.lanes_of(g).dividers) for g in p.stack_order) if side else len(p.lanes.dividers)
        self.lane_count.setText(f"{n} lane{'' if n == 1 else 's'}   <span style='color:{theme.C['dim']};font-weight:400;font-size:13px'>from "
                                f"{dividers} divider{'' if dividers == 1 else 's'}</span>")
        self.outer.blockSignals(True)
        self.outer.setChecked(ws.lane_set.outer_lanes)
        self.outer.blockSignals(False)
        self.outer.setToolTip("The strips before the first and after the last divider are lanes too"
                              + (f" (for the chosen gel, {ws.gel_name(ws.lane_gel)})" if side else ""))
        self.lane_tool.setToolTip("Each gel has its own lane dividers: click between lanes on any gel" if side else
                                  ws.lanes_tool_note if ws.lanes_tool_off else "")
        self.clear.setToolTip(f"Clears the dividers of the chosen gel, {ws.gel_name(ws.lane_gel)}" if side else "")
        self.lane_note.setText(ws.lane_find_note or "")
        self.lane_note.setVisible(bool(ws.lane_find_note))
        self.clear.setEnabled(bool(ws.lane_set.dividers))
        if not self.quick.hasFocus() and not ws.typing_quick:
            ws.quick_labels = ql.shorthand(p)
        self.quick.blockSignals(True)
        set_idle(self.quick, ws.quick_labels)
        self.quick.blockSignals(False)
        self.copy_lanes.setEnabled(bool(ql.shorthand(p)))
        self.warn.setText(ws.last_error or "")
        self.warn.setVisible(bool(ws.last_error))
        count = ql.lane_count(ql.shorthand(p))
        if n == 0:
            self.status.setText(f"{count} lane labels ready. Place the lane dividers (L) and each label appears on its "
                                "lane." if count else "You can type the labels before or after placing the lanes.")
        elif ws.labels_that_dont_fit is not None:
            self.status.setText(f"⚠ {count} labels for {n} lanes")
        else:
            self.status.setText("")
        self.status.setVisible(bool(self.status.text()))
        self.group_hint.setVisible(n > 1 and not any(r.type == "groups" and r.groups for r in p.rows))
        angle = p.label_angle
        self.angle.blockSignals(True)
        if not self.angle.hasFocus():
            self.angle.setValue(angle)
        self.angle.blockSignals(False)
        self.angle_steps.set(next((k for k in ("0", "45", "90") if abs(float(k) - angle) < 1e-9), ""))
        for w in (self.angle, self.angle_steps):   # there has to be a row of lane labels to stand at an angle
            w.setEnabled(any(r.type == "lanes" for r in p.rows))
        overlap = ws.lane_label_overlap
        self.overlap_row.setVisible(overlap is not None)
        self.overlap.setText("Lane labels overlap." + ("" if overlap == "turn" else " Shorten them or widen the gel."))
        self.set_45.setVisible(overlap == "turn")
        self._refresh_rows()
        self._refresh_lanes()
        set_idle(self.title, p.title or "")
        for kind, st in self.steppers.items():
            st.set_value(p.style.size_for_kind(kind))

    def _refresh_rows(self):
        p = self.ws.project
        sig = tuple((r.type, len(r.groups)) for r in p.rows)
        if sig != self._rows_sig:
            self._rows_sig = sig
            clear_layout(self.rows_box)
            self._row_widgets = []
            for ri in reversed(range(len(p.rows))):   # top to bottom
                self._row_widgets.append(self._row_card(ri))
        for ri, (name_field, group_fields, underline, angle) in self._row_widgets:
            if ri >= len(p.rows):
                continue
            row = p.rows[ri]
            if angle is not None:
                spin, steps = angle
                spin.blockSignals(True)
                if not spin.hasFocus():
                    spin.setValue(row.rotation)
                spin.blockSignals(False)
                steps.set(next((k for k in ("0", "45", "90") if abs(float(k) - row.rotation) < 1e-9), ""))
            set_idle(name_field, row.name or "")
            for gi, (tf, a, b) in enumerate(group_fields):
                if gi < len(row.groups):
                    g = row.groups[gi]
                    set_idle(tf, g.text)
                    for spin, v in ((a, g.first), (b, g.last)):
                        if not spin.hasFocus():
                            spin.blockSignals(True)
                            spin.setMaximum(max(p.lane_count, g.last, 1))
                            spin.setValue(v)
                            spin.blockSignals(False)
            if underline is not None:
                underline.blockSignals(True)
                underline.setChecked(row.underline)
                underline.blockSignals(False)

    def _row_card(self, ri: int):
        ws, row = self.ws, self.ws.project.rows[ri]
        card = QFrame()
        card.setProperty("card", True)
        v = QVBoxLayout(card)
        v.setContentsMargins(10, 8, 10, 8)
        v.setSpacing(5)
        name = QLineEdit()
        name.setPlaceholderText("Row title" if row.type == "lanes" else "Row title (e.g. µM)")
        name.editingFinished.connect(lambda: ws.set_row_name(ri, name.text()) if ri < len(ws.project.rows)
                                     and name.text() != (ws.project.rows[ri].name or "") else None)
        v.addWidget(hrow(QLabel("Abc" if row.type == "lanes" else "▤"), name,
                         button("✕", lambda: ws.delete_row(ri), "link", "Delete this row")))
        groups = []
        underline = None
        angle = None
        if row.type == "groups":
            for gi, g in enumerate(row.groups):
                tf = QLineEdit(g.text)
                tf.setMinimumWidth(84)
                tf.editingFinished.connect(lambda gi=gi, tf=tf: ws.update_group(ri, gi, text=tf.text())
                                           if tf.text() != ws.project.rows[ri].groups[gi].text else None)
                a, b = QSpinBox(), QSpinBox()
                for s in (a, b):
                    s.setMinimum(1)
                    s.setMaximum(max(ws.project.lane_count, g.last, 1))
                    # two digits at least, three or more when there are that many lanes; 32 px of buttons, padding and frame, 2 to spare
                    fit_width(s, "88", str(s.maximum()), floor=52, chrome=34)
                a.setValue(g.first)
                b.setValue(g.last)
                a.valueChanged.connect(lambda val, gi=gi: ws.update_group(ri, gi, first=val))
                b.valueChanged.connect(lambda val, gi=gi: ws.update_group(ri, gi, last=val))
                v.addWidget(hrow(tf, label("lanes", "caption"), a, QLabel("–"), b,
                                 button("⊖", lambda _=False, gi=gi: ws.delete_group(ri, gi), "link", "Remove"), grow=0))
                groups.append((tf, a, b))
            underline = QCheckBox("Underline")
            underline.toggled.connect(lambda on: ws.set_underline(ri, on))
            v.addWidget(hrow(button("⊕ Add group", lambda: ws.add_group(ri), "link"), "stretch", underline))
            spin = AngleSpin()   # these labels stand at an angle of their own, over the middle of their lanes; the underline stays flat
            spin.setRange(-360, 360)
            spin.setDecimals(1)
            spin.setSingleStep(1)
            spin.setSuffix("°")
            spin.setButtonSymbols(QDoubleSpinBox.ButtonSymbols.NoButtons)
            spin.setToolTip("0° is level, 90° is straight up. Press Enter to apply. The underline stays level.")
            spin.editingFinished.connect(lambda: ws.set_row_angle(ri, spin.value())
                                         if ri < len(ws.project.rows) and differs(spin, ws.project.rows[ri].rotation)
                                         else None)
            steps = Segmented([("0", "0°"), ("45", "45°"), ("90", "90°")])
            steps.chosen.connect(lambda k: (ws.set_row_angle(ri, float(k)), self.refresh()))
            v.addWidget(hrow(QLabel("Angle"), spin, "stretch", steps))
            angle = (spin, steps)
        else:
            v.addWidget(label("One label per lane: see Lane labels below.", "caption"))
        self.rows_box.addWidget(card)
        return ri, (name, groups, underline, angle)

    def _refresh_lanes(self):
        p = self.ws.project
        row = next((r for r in p.rows if r.type == "lanes"), None)
        labels = list(row.labels) if row else []
        n = max(p.lane_count, len(labels))
        if n != self._lanes_sig:
            self._lanes_sig = n
            clear_layout(self.lanes_grid)
            self._lane_fields = []
            for i in range(n):
                row = LaneLabelRow(self.ws, i + 1, n)
                row.field.editingFinished.connect(lambda i=i, f=row.field: self._lane_edited(i, f))
                self.lanes_grid.addWidget(row, i, 0)
                self._lane_fields.append(row.field)
        for i, f in enumerate(self._lane_fields):
            set_idle(f, (labels[i] if i < len(labels) else "").replace("\n", "\\n"))

    def _lane_edited(self, i, f):
        v = f.text().replace("\\n", "\n")
        row = next((r for r in self.ws.project.rows if r.type == "lanes"), None)
        cur = row.labels[i] if row and i < len(row.labels) else ""
        if v != cur:
            self.ws.set_lane_label(i + 1, v)


LANE_MIME = "application/x-gelscribe-lane-place"


class _Grip(QLabel):
    """A lane's number in the Lane labels list, the handle a label is dragged by."""

    def __init__(self, text: str, start: Callable[[], None]):
        super().__init__(text)
        self.setProperty("caption", True)
        self._start, self._at = start, None

    def mousePressEvent(self, e):
        self._at = e.position().toPoint() if e.button() == Qt.MouseButton.LeftButton else None

    def mouseMoveEvent(self, e):
        if self._at is not None and (e.position().toPoint() - self._at).manhattanLength() >= 6:
            self._at = None
            self._start()


class LaneLabelRow(QWidget):
    """One lane's field in the Lane labels list. Dragging the number onto another row moves the label to that lane, the
    ones in between moving along a lane; the lanes themselves stay where they are."""

    def __init__(self, ws: Workspace, lane: int, count: int):
        super().__init__()
        self.ws, self.lane, self.count = ws, lane, count
        h = QHBoxLayout(self)
        h.setContentsMargins(0, 0, 0, 0)
        h.setSpacing(8)
        self.grip = _Grip(f"≡ {lane}", self._drag)
        self.grip.setFixedWidth(text_width(self.grip, f"≡ {count}", pad=4))
        self.grip.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.grip.setCursor(Qt.CursorShape.OpenHandCursor)
        self.grip.setToolTip("Drag to move this label to another lane")
        self.field = QLineEdit()
        self.field.setPlaceholderText(f"lane {lane}")
        self.field.setAcceptDrops(False)   # a label dropped on the field lands on this row, not in its text
        h.addWidget(self.grip)
        h.addWidget(self.field, 1)
        self.setAcceptDrops(True)
        self.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.customContextMenuRequested.connect(self._menu)

    def _drag(self):
        md = QMimeData()
        md.setData(LANE_MIME, f"{id(self.ws)}:{self.lane}".encode())
        drag = QDrag(self.grip)
        drag.setMimeData(md)
        drag.exec(Qt.DropAction.MoveAction)

    def _source(self, e) -> Optional[int]:
        """The dragged label's lane, when it comes from this window's own list."""
        if not e.mimeData().hasFormat(LANE_MIME):
            return None
        who, _, lane = bytes(e.mimeData().data(LANE_MIME)).decode().partition(":")
        return int(lane) if who == str(id(self.ws)) and lane.isdigit() else None

    def _mark(self, on: bool):
        self.setStyleSheet(f"LaneLabelRow {{ border: 1.5px solid {theme.ACCENT}; border-radius: 6px; }}" if on else "")

    def dragEnterEvent(self, e):
        if self._source(e) is not None:
            e.acceptProposedAction()
            self._mark(True)

    def dragLeaveEvent(self, e):
        self._mark(False)

    def dropEvent(self, e):
        self._mark(False)
        src = self._source(e)
        if src is not None and src != self.lane:
            e.acceptProposedAction()
            QTimer.singleShot(0, lambda: self.ws.move_lane_label(src, self.lane))   # after the drag ends: the list is rebuilt

    def _menu(self, pos):
        m = QMenu(self)
        up = m.addAction("Move Up", lambda: self.ws.move_lane_label(self.lane, self.lane - 1))
        up.setEnabled(self.lane > 1)
        down = m.addAction("Move Down", lambda: self.ws.move_lane_label(self.lane, self.lane + 1))
        down.setEnabled(self.lane < self.count)
        m.exec(self.mapToGlobal(pos))


# ---------------------------------------------------------------------------------------------------- ladder


class LadderPanel(Panel):
    def __init__(self, ws: Workspace):
        super().__init__(ws)
        self.add(section("Ladder"))
        self.preset = narrow(QComboBox())
        self.preset.activated.connect(lambda i: ws.choose_preset(self.preset.itemData(i)))
        self.add(self.preset)
        self.system_label = label("Gel & buffer", "caption")
        self.system = narrow(QComboBox())
        self.system.activated.connect(lambda i: ws.choose_system(self.system.itemData(i)))
        self.add(self.system_label, self.system)
        self.note = QLabel()
        self.note.setWordWrap(True)
        self.note.setProperty("caption", True)
        self.note.setOpenExternalLinks(True)
        self.add(self.note)
        self.sizes_title = label("Sizes, largest first", "caption")
        self.add(self.sizes_title)
        self.sizes = QLineEdit()
        self.sizes.returnPressed.connect(lambda: ws.set_ladder_sizes(self.sizes.text()))
        self.add(self.sizes)
        self.add(hrow(button("Use these sizes", lambda: ws.set_ladder_sizes(self.sizes.text())), "stretch",
                      button("Save as my ladder…", self._save)))
        self.gap()
        self.add(section("Placement"))
        self.side = Segmented([("left", "Left"), ("right", "Right")])
        self.side.chosen.connect(ws.set_ladder_side)
        self.unit = QLineEdit()
        fit_width(self.unit, "kDa", "bases", floor=60)
        self.unit.editingFinished.connect(lambda: ws.set_unit(self.unit.text()) if ws.project.ladder is None
                                          or self.unit.text() != ws.project.ladder.unit else None)
        self.add(hrow(self.side, self.unit, "stretch"))
        self.size = SizeStepper(ws.project.style.size_for_kind("ladder"))
        self.size.changed.connect(lambda v: ws.set_kind_size(v, "ladder"))
        self.add(hrow(QLabel("Text size"), "stretch", self.size))
        self.unit_title = QLabel("kDa label")
        self.place = button("Place…", self._place, tip="Click on the figure where it goes")
        self.unit_auto = button("Automatic", lambda: ws.set_unit_y(None), tip="Back above the top of the gel")
        self.add(hrow(self.unit_title, "stretch", self.place,
                      self.unit_auto))
        self.gap()
        self.add(section_help("Ticks, top to bottom",
                              "Each click on a ladder band suggests the next size in the list. Press Enter to accept it, or pick another. When you "
                              "correct a size, the guesses around it follow.",
                              "Skip bands that aren't ladder proteins, like the dye front."))
        self.click_hint = label("Click each ladder band on the gel, top first", "hint")
        self.mark = button("Mark Ladder Bands", lambda: ws.set_tool("ladder"), "primary", "Switches to the Ladder Ticks tool")
        self.mark_row = hrow(self.mark, "stretch")
        self.add(self.click_hint, self.mark_row)
        self.find_lane = QComboBox()
        self.find_lane.setSizeAdjustPolicy(QComboBox.SizeAdjustPolicy.AdjustToContents)
        self.find_lane_text = label("", "caption")
        self.find_button = button("Find Bands", lambda: ws.find_ladder_bands(self.find_lane.currentData() or 1),
                                  tip="Ticks every band it finds in the ladder's lane and guesses the sizes from the top. "
                                      "Check each one: delete or skip what isn't a ladder band.")
        self.add(hrow(self.find_button, self.find_lane_text, self.find_lane, "stretch"))
        self.find_note = label("", "caption")
        self.add(self.find_note)
        self.ticks_grid = QGridLayout()
        self.ticks_grid.setVerticalSpacing(4)
        self.add(self.ticks_grid)
        self.confirm = button("Confirm all", ws.confirm_ticks)
        self.add(hrow(button("Assign top-down", ws.assign_top_down,
                             tip="Give the ladder's sizes, in order, to the ticks that aren't skipped. A gel with its own ladder starts again from "
                                 "the top, and ticks hidden by a crop keep theirs. Marked as guesses until confirmed."), "stretch", self.confirm))
        self.guess_note = label("Dashed sizes are guesses. Check each against your ladder, then confirm.", "warn")
        self.add(self.guess_note)
        self.warn = label("", "warn")
        self.add(self.warn)
        self.box.addStretch(1)
        self._ticks_sig = None
        self._presets_sig = None

    def _save(self):
        name, ok = QInputDialog.getText(self, "Save as my ladder", "Name for this ladder:")
        if ok and name.strip():
            self.ws.save_custom_ladder(name.strip())

    def _place(self):
        if self.ws.placing_unit:   # clicked again: never mind
            self.ws.placing_unit = False
            self.ws.view_changed.emit()
        else:
            self.ws.begin_placing_unit()

    def _count_notes(self, p, bands) -> list[str]:
        """"N ticks for M ladder sizes." wherever the count doesn't match the list, for each group of gels that carries one ladder on.
        Skipped ticks and ticks hidden by a crop don't count."""
        sizes = self.ws.ladder_sizes
        out, groups = [], p.ladder_groups
        for gels in groups if sizes else []:
            count = sum(1 for b in bands if not b.ignore and b.strip in gels and p.is_in_figure(b.strip, b.y))
            if count == len(sizes) or count == 0 and len(groups) > 1:
                continue
            places = sorted(p.position_of(k) + 1 for k in gels)
            who = "" if len(groups) == 1 else f"Gel {places[0]}: " if len(places) == 1 else f"Gels {places[0]} to {places[-1]}: "
            out.append(f"{who}{count} ticks for {len(sizes)} ladder sizes.")
        return out

    def refresh(self):
        ws, p = self.ws, self.ws.project
        presets = lib.all_presets()
        sig = tuple(x.id for x in presets)
        if sig != self._presets_sig:
            self._presets_sig = sig
            self.preset.clear()
            for x in presets:
                self.preset.addItem(x.display_name, x.id)
        if self.preset.count() > len(presets):
            self.preset.removeItem(len(presets))
        i = self.preset.findData(ws.preset_id) if ws.preset_id is not None else -1
        if i < 0:   # the figure's own, which isn't in the library
            self.preset.addItem((p.ladder.name if p.ladder else None) or "Custom", None)
            i = len(presets)
        self.preset.setCurrentIndex(i)
        pr = ws.preset
        systems = pr.systems if pr else []
        self.system.clear()
        for s in systems:
            self.system.addItem(s.name, s.id)
        cur = ws.system
        if cur:
            self.system.setCurrentIndex(max(0, self.system.findData(cur.id)))
        self.system.setVisible(bool(systems))
        self.system_label.setVisible(bool(systems))
        note = ""
        if pr and systems:
            note = "Prestained bands run at different apparent sizes on each gel and buffer."
        if pr and pr.source:
            note += f" Check the <a href='{pr.source}' style='color:{theme.C['link']}'>vendor datasheet</a>."
        if pr and pr.notes and not systems:
            note += " " + pr.notes
        self.note.setText(note.strip())
        self.note.setVisible(bool(note))
        set_idle(self.sizes, ", ".join(format_size(s) for s in ws.ladder_sizes))
        lad = p.ladder
        self.sizes_title.setText(f"Sizes, largest first ({lad.unit if lad else pr.unit if pr else 'kDa'})")
        self.click_hint.setVisible(ws.tool == "ladder")
        self.mark_row.setVisible(ws.tool != "ladder")
        self.side.set(lad.side if lad else "left")
        set_idle(self.unit, lad.unit if lad else (pr.unit if pr else "kDa"))
        self.unit_title.setText(f"{lad.unit if lad else 'kDa'} label")
        self.place.setText("Click on the figure…" if ws.placing_unit else "Place…")
        self.unit_auto.setEnabled(lad is not None and lad.unit_y is not None)
        self.size.set_value(p.style.size_for_kind("ladder"))
        bands = lad.bands if lad else []
        choose = not bands and p.lane_count > 1
        if self.find_lane.count() != (p.lane_count if choose else 0):
            asked = self.find_lane.currentData()
            self.find_lane.clear()
            for n in range(1, p.lane_count + 1 if choose else 1):
                self.find_lane.addItem(f"{n}", n)
            self.find_lane.setCurrentIndex(max(0, self.find_lane.findData(asked)))
        self.find_lane.setVisible(choose)
        self.find_lane_text.setVisible(True)
        self.find_lane_text.setText("in lane" if choose else f"in lane {ws.ladder_find_lane(self.find_lane.currentData() or 1)}")
        self.find_note.setText(ws.ladder_find_note or "")
        self.find_note.setVisible(bool(ws.ladder_find_note))
        # with several gels, each gel's ticks under its name, top to bottom; y in that gel's own pixels
        groups = [None] if not p.strips else p.stack_order
        sig = (len(bands), tuple(b.strip for b in bands), tuple(groups))
        if sig != self._ticks_sig:
            self._ticks_sig = sig
            clear_layout(self.ticks_grid)
            self._tick_fields = [None] * len(bands)
            row = 0
            for k in groups:
                members = [i for i, b in enumerate(bands) if b.strip == k or not p.strips]
                if p.strips and members:
                    self.ticks_grid.addWidget(label(ws.gel_name(k), "caption"), row, 0, 1, 4)
                    row += 1
                for i in members:
                    y = label("", "caption")
                    f = QLineEdit()
                    fit_width(f, "10000.00", "skip", floor=80)
                    f.returnPressed.connect(lambda i=i, f=f: self._tick_edited(i, f, True))
                    f.editingFinished.connect(lambda i=i, f=f: self._tick_edited(i, f))
                    mark = label("", "caption")
                    dl = button("✕", lambda _=False, i=i: ws.delete_tick(i), "link", "Delete this tick")
                    self.ticks_grid.addWidget(y, row, 0)
                    self.ticks_grid.addWidget(f, row, 1)
                    self.ticks_grid.addWidget(mark, row, 2)
                    self.ticks_grid.addWidget(dl, row, 3)
                    self._tick_fields[i] = (y, f, mark)
                    row += 1
                if not p.strips:
                    break
        for i, fields in enumerate(self._tick_fields):
            if fields is None:
                continue
            y, f, mark = fields
            if i < len(bands):
                b = bands[i]
                y.setText(f"y {int(b.y)}")
                set_idle(f, "skip" if b.ignore else (format_size(b.size) if b.size is not None else ""))
                mark.setText("guess" if b.auto else "")
        guesses = any(b.auto for b in bands)
        self.guess_note.setVisible(guesses)
        self.confirm.setEnabled(guesses)
        w = (self._count_notes(p, bands) if bands else []) + p.ladder_warnings
        self.warn.setText("\n".join(w))
        self.warn.setVisible(bool(w))

    def _tick_edited(self, i, f, entered=False):
        """What a tick's field holds, once it is left or Enter is pressed. A guess stays one when its field is left as it was; Enter
        confirms it."""
        t = f.text().strip()
        lad = self.ws.project.ladder
        bands = lad.bands if lad else []
        if i >= len(bands):
            return
        b = bands[i]
        if not entered and t == ("skip" if b.ignore else format_size(b.size) if b.size is not None else ""):
            return
        if t.lower() == "skip":
            if not bands[i].ignore:
                self.ws.set_tick(i, None, ignore=True)
            return
        v = parse_band_size(t, lad.unit or "kDa", self.ws.ladder_sizes) if t else None
        if t and v is None:   # not a size: as it was
            f.setText(format_size(b.size) if b.size is not None else "")
            return
        if v != bands[i].size or bands[i].auto:
            self.ws.set_tick(i, v, ignore=False if bands[i].ignore else None)


# ---------------------------------------------------------------------------------------------------- names


class NamesPanel(Panel):
    def __init__(self, ws: Workspace):
        super().__init__(ws)
        self.add(section_help("Band names", "Click the band in the lane next to the edge, then type its name. The name goes beside the gel at that "
                                            "height."))
        self.start = hrow(button("Name a Band", lambda: ws.set_tool("names"), "primary", "Switches to the Band Names tool"), "stretch")
        self.add(self.start)
        self.hint = label("Click a band next to the edge", "hint")
        self.add(self.hint)
        self.list = QVBoxLayout()
        self.list.setSpacing(8)
        self.add(self.list)
        self.box.addStretch(1)
        self._sig = None
        self._cards = []

    def refresh(self):
        ws, p = self.ws, self.ws.project
        self.hint.setVisible(ws.tool == "names")
        self.start.setVisible(ws.tool != "names")
        sig = len(p.annotations)
        if sig != self._sig:
            self._sig = sig
            clear_layout(self.list)
            self._cards = []
            for i in range(len(p.annotations)):
                card = QFrame()
                card.setProperty("card", True)
                v = QVBoxLayout(card)
                v.setContentsMargins(10, 8, 10, 8)
                gel = label("", "caption")
                v.addWidget(gel)
                text = QLineEdit()
                text.setToolTip("\\n starts a new line")
                text.editingFinished.connect(lambda i=i, t=text: self._text(i, t))
                v.addWidget(hrow(text, button("✕", lambda _=False, i=i: ws.delete_name(i), "link", "Delete")))
                marker = Segmented([("arrow", "Arrow"), ("tick", "Tick"), ("bracket", "Bracket"), ("none", "Text")])
                marker.chosen.connect(lambda k, i=i: ws.update_name(i, lambda a: setattr(a, "marker", k)))
                v.addWidget(marker)
                side = Segmented([("left", "Left"), ("right", "Right")])
                side.chosen.connect(lambda k, i=i: ws.update_name(i, lambda a: setattr(a, "side", k)))
                from ..core.model import Role
                size = SizeStepper(p.style.size_for(Role("annotation", i)))
                size.changed.connect(lambda val, i=i: ws.set_label_size(val, Role("annotation", i)))
                v.addWidget(hrow(side, "stretch", size))
                self.list.addWidget(card)
                self._cards.append((gel, text, marker, side, size))
        from ..core.model import Role
        for i, (gel, text, marker, side, size) in enumerate(self._cards):
            if i < len(p.annotations):
                a = p.annotations[i]
                gel.setText(ws.gel_name(a.strip))
                gel.setVisible(bool(p.strips))
                set_idle(text, a.text.replace("\n", "\\n"))
                marker.set(a.marker)
                side.set(a.side)
                size.set_value(p.style.size_for(Role("annotation", i)))

    def _text(self, i, t):
        v = t.text().replace("\\n", "\n")
        if i < len(self.ws.project.annotations) and v != self.ws.project.annotations[i].text:
            self.ws.update_name(i, lambda a: setattr(a, "text", v))
            self.ws.remember_name(v)


# ---------------------------------------------------------------------------------------------------- export


FILE_NAMES_HELP = "File names can identify samples or people. The SHA-256 fingerprints stay either way."


class ExportPanel(Panel):
    def __init__(self, ws: Workspace):
        super().__init__(ws)
        self.heading = section("Export")
        self.add(self.heading)
        # what these give with a gel on view: that gel, not the whole figure
        self.subject = label("", "caption")
        self.problem = label("", "warn")
        self.mixed = label("", "caption")
        self.guesses = label("", "warn")
        self.check = button("Check them", lambda: ws.choose_tab("ladder"))
        self.guess_row = hrow(self.guesses, self.check, grow=0)
        self.add(self.subject, self.problem, self.mixed, self.guess_row)
        self.rows = {}
        for fmt in ("pdf", "tiff", "png", "svg"):
            b = ElidedButton(inset=24)   # the details give way (…) if the panel is narrow; the tooltip has them whole
            b.setStyleSheet("text-align: left; padding: 9px 12px;")
            b.clicked.connect(lambda _=False, f=fmt: self.window().export(f))
            self.rows[fmt] = b
            self.add(b)
        self.copy = button("Copy Figure", lambda: self.window().copy_figure(), tip="A picture (PDF and PNG) for other apps, and the figure "
                                                                                 "itself for another GelScribe project")
        self.add(self.copy)
        self.gap()
        self.add(section("Provenance"))
        self.names = QCheckBox("Include file names in exported files")
        self.names.setToolTip(FILE_NAMES_HELP)
        self.names.toggled.connect(lambda v: ws.set_export_file_names(v) if v != ws.project.export_file_names else None)
        self.add(self.names)
        self.add(label(FILE_NAMES_HELP, "caption"))
        self.prov = QLabel()
        self.prov.setWordWrap(True)
        self.prov.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        self.prov.setFont(QFontDatabase.systemFont(QFontDatabase.SystemFont.FixedFont))
        self.prov.setObjectName("prov")
        self.add(self.prov)
        self.intact = QLabel()
        self.intact.setWordWrap(True)   # "…" and the names of gels that don't match can be long
        self.add(self.intact)
        self.box.addStretch(1)

    def refresh(self):
        ws = self.ws
        if ws.layout is None:
            return
        gel = ws.export_subject
        self.heading.setText(f"Export {gel}".upper() if gel else "EXPORT")
        self.copy.setText(ws.copy_title)
        count = ws.guessed_export_sizes
        self.check.setText("Check it" if count == 1 else "Check them")
        self.guess_row.setVisible(count > 0)
        for w, text in ((self.subject, f"{gel} on its own, as its view shows it, with the figure's labels. Choose Figure above the canvas to export "
                                       "the whole figure." if gel else None),
                        (self.problem, ws.active_problem if gel else ws.unreadable_gel), (self.mixed, ws.mixed_contrast_note),
                        (self.guesses, ws.guessed_sizes_note(count))):
            w.setText(text or "")
            w.setVisible(bool(text))
        r = ws.resampled_export_dpi
        n = ws.native_dpi
        details = {"pdf": "Vector text, gel embedded losslessly",
                   "tiff": f"{int(r)} dpi, LZW, gel resampled" if r else f"Native {n} dpi, LZW, gel pixels 1:1",
                   "png": f"{int(r)} dpi, gel resampled" if r else f"Native {n} dpi, gel pixels 1:1",
                   "svg": "Editable text, gel as lossless PNG"}
        for fmt, b in self.rows.items():
            b.setText(f"{fmt.upper():<6}  {details[fmt]}")   # (ElidedButton keeps the whole text for its tooltip)
        self.names.setChecked(ws.project.export_file_names)
        try:
            self.prov.setText(breakable(ws.export_info().description))
        except ImageError as e:   # a gel whose image can't be read: there's no figure to describe
            self.prov.setText(str(e))
        gels = ws.gels_intact()
        checks = [(n, ok) for n, ok in gels if ok is not None]
        bad = [n for n, ok in checks if not ok]
        if not checks:
            text = ""
        elif len(gels) == 1:
            text = "✔  Image matches its import fingerprint" if not bad else "⚠  Image does not match its import fingerprint"
        else:
            text = ("✔  Every image matches its import fingerprint" if not bad else
                    f"⚠  {', '.join(bad)} {'does' if len(bad) == 1 else 'do'} not match the import fingerprint")
        self.intact.setText(text)
        self.intact.setStyleSheet(f"color: {theme.C['ok'] if not bad else theme.C['warn']};")


# ---------------------------------------------------------------------------------------------------- the inspector


class Inspector(QFrame):
    BASE_WIDTH = 356   # at the usual font; wider when the font, or what a panel shows, needs it (see fit_width)

    def __init__(self, ws: Workspace):
        super().__init__()
        self.ws = ws
        self.setObjectName("inspector")
        self.setFixedWidth(self.BASE_WIDTH)
        v = QVBoxLayout(self)
        v.setContentsMargins(0, 8, 0, 0)
        v.setSpacing(4)
        tabs = QHBoxLayout()
        self.tabs_layout = tabs
        tabs.setContentsMargins(10, 0, 10, 4)
        tabs.setSpacing(4)
        self.tab_buttons = {}
        for key, title, contents, _icon in TABS:
            b = QToolButton()
            b.setProperty("tab", True)
            b.setText(title)
            b.setToolButtonStyle(Qt.ToolButtonStyle.ToolButtonTextUnderIcon)
            b.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
            b.setCursor(Qt.CursorShape.PointingHandCursor)
            b.setFocusPolicy(Qt.FocusPolicy.TabFocus)
            b.setToolTip(contents)
            b.clicked.connect(lambda _=False, k=key: ws.choose_tab(k))
            b.setCheckable(True)
            b.setIconSize(QSize(18, 18))
            b.setAccessibleName(title)
            self.tab_buttons[key] = b
            tabs.addWidget(b, 1)
        self.retheme()
        v.addLayout(tabs)
        line = QFrame()
        line.setFixedHeight(1)
        line.setObjectName("rule")
        v.addWidget(line)
        self.scroll = QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        v.addWidget(self.scroll, 1)
        from .figure_panel import FigurePanel   # (they build on this module's panels, so they come in here)
        from .measure_panel import MeasurePanel
        self.panels = {"labels": LabelsPanel(ws), "ladder": LadderPanel(ws), "names": NamesPanel(ws),
                       "measure": MeasurePanel(ws), "figure": FigurePanel(ws), "export": ExportPanel(ws)}
        self.holder = QWidget()
        hv = QVBoxLayout(self.holder)
        hv.setContentsMargins(0, 0, 0, 0)
        for p in self.panels.values():
            hv.addWidget(p)
        self.scroll.setWidget(self.holder)
        self._current = None
        for c in self.panels["figure"].cards.values():
            c.folded.connect(self._fit_width)
        for c in self.folding:
            c.folded.connect(self._fit_width)
        ws.changed.connect(self.refresh)
        ws.view_changed.connect(self.refresh)
        ws.reveal.connect(self.reveal)
        self.refresh()

    def needed_width(self, tab: Optional[str] = None) -> int:
        """The width that shows the tab row and the panel (with its scroll bar) whole, so nothing is cut off at the right
        edge, whatever the font; never less than the usual width."""
        tab = tab or self.ws.inspector_tab
        m = self.tabs_layout.contentsMargins()
        row = sum(b.sizeHint().width() for b in self.tab_buttons.values()) + self.tabs_layout.spacing() * (len(self.tab_buttons) - 1)
        row += m.left() + m.right()
        sb = self.scroll.verticalScrollBar()
        bar = max(sb.sizeHint().width(), sb.width(), self.style().pixelMetric(QStyle.PixelMetric.PM_ScrollBarExtent, None, sb))
        panel = self.panels[tab].minimumSizeHint().width() + bar + 2 * self.scroll.frameWidth()
        return max(self.BASE_WIDTH, row, panel)

    def _fit_width(self):
        w = self.needed_width()
        if w != self.width():
            self.setFixedWidth(w)

    def refresh(self):
        self._fit_width()
        tab = self.ws.inspector_tab
        if tab != self._current:
            self._current = tab
            for k, p in self.panels.items():
                p.setVisible(k == tab)
            self.scroll.verticalScrollBar().setValue(0)
        for k, b in self.tab_buttons.items():
            b.setChecked(k == tab)
        if self.ws.has_image:
            self.panels[tab].refresh()
            self._fit_width()   # what the panel now shows may need more room

    @property
    def folding(self) -> list:
        p = self.panels["labels"]
        return [p.sizes, p.reuse_section]

    def retheme(self):
        for key, _title, _contents, name in TABS:
            self.tab_buttons[key].setIcon(icons.icon(name))
        if hasattr(self, "panels"):
            for c in self.folding:
                c.show_state()

    def reveal(self, card: str):
        """The card of the Figure tab a tool, a menu or the badge asked for: opened, and scrolled to the top once laid out."""
        self._scroll_to(self.panels["figure"].reveal(card))

    def show_text_sizes(self):
        """The text sizes of the Lanes tab (the button in the row of tools)."""
        c = self.panels["labels"].sizes
        c.set_open(True)
        self._scroll_to(c)

    def _scroll_to(self, c: QWidget):
        def go():
            if c.isVisible():
                self.scroll.verticalScrollBar().setValue(c.mapTo(self.holder, QPoint(0, 0)).y() - 8)
        QTimer.singleShot(50, self, go)
