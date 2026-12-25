"""The inspector's Figure tab: three groups (the gels, the chosen gel's image, the whole figure), whose parts are cards that open and
close. Closed, a card says how things stand in a line; a problem is always written out. The "?" has the longer explanations."""
from __future__ import annotations

from typing import Optional

from PySide6.QtCore import QPoint, Qt, QTimer, Signal
from PySide6.QtGui import QFontDatabase
from PySide6.QtWidgets import (QAbstractItemView, QCheckBox, QComboBox, QDoubleSpinBox, QFrame, QHBoxLayout, QLabel, QLineEdit, QListWidget,
                               QSlider, QVBoxLayout, QWidget)

from ..core import links
from ..core.model import GelProject, format_size, parse_separator, separator_rgb
from ..core.overlay import note as overlay_note
from . import icons, theme
from .editors import FitDoubleSpinBox, button, differs, fit_width, label
from .inspector import DragSlider, Histogram, Panel, Segmented, clear_layout, hrow, narrow
from .workspace import CONTRAST_CHANNELS, Workspace

KEEP_HELP = ("Each gel has its own setting. A gel scanned at a slightly different size needs it off to be stretched "
             "into line.")
OWN_LADDER_HELP = "Its ladder sizes start again from the top instead of carrying on from the gel above."
ONE_GEL_HELP = ["More gels go under this one, each with a line above it, and share its lanes and labels."]
GELS_HELP = ["Click a gel to work on it, here or in the figure (Select tool): everything under Image acts on the chosen gel. Double-click one to "
             "see it on its own. Drag one up or down to change the order.",
             "Side by side, every gel has its own lanes, numbered across all of them. Each gel's shift and stretch start over when the "
             "arrangement changes.",
             "Own ladder: this gel's ladder sizes start again from the top instead of carrying on from the gel above."]
ALIGN_HELP = {
    "side": "Drag the gel up or down in the figure (Select tool), or Auto-align, until its bands line up with the other gels'. Its lane "
            "dividers are its own: set them on it with the Lane tool.",
    "stack": "Drag the gel sideways in the figure (Select tool), or Auto-align, until its lanes sit between the dividers.",
    "side_lanes": "Every other gel is placed up or down against this one. Choose a gel to line it up; each gel's own lane dividers are set "
                  "with the Lane tool, on any gel.",
    "stack_lanes": "This gel's lane dividers are the ones every gel uses. Drag any gel sideways in the figure (Select tool) to line the edges "
                   "up, or choose another gel to line it up on its own."}
#: what the LANES tag means, by whether the gels are side by side
LANES_TAG_HELP = {True: "The other gels are lined up against this one. Each gel has its own lane dividers",
                  False: "Its lane dividers are the ones every gel uses"}

# ---------------------------------------------------------------------------------------------------- groups and cards

CARD_TITLES = {"align": "Align & link", "line": "Line between gels", "contrast": "Brightness & Contrast", "crop": "Crop",
               "rotate": "Rotate & Flip", "pixels": "Original pixels", "size": "Size & lines", "font": "Font"}
CARDS_KEY = "openFigureCards"


def open_cards(settings) -> set:
    """The cards the user left open; at first only Brightness & Contrast."""
    v = settings.value(CARDS_KEY)
    return {"contrast"} if v is None else set(str(v).split(",")) & set(CARD_TITLES)


class HelpPopup(QFrame):
    """What a "?" shows: a paragraph for each entry."""

    def __init__(self, about: str, text: list, parent: QWidget):
        super().__init__(parent, Qt.WindowType.Popup | Qt.WindowType.FramelessWindowHint)
        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
        self.setObjectName("help")
        v = QVBoxLayout(self)
        v.setContentsMargins(14, 12, 14, 12)
        v.setSpacing(8)
        head = QLabel(about)
        head.setStyleSheet("font-weight: 700;")
        for w in (head, *(QLabel(t) for t in text)):
            w.setTextFormat(Qt.TextFormat.PlainText)
            w.setWordWrap(True)
            w.setFixedWidth(270)
            v.addWidget(w)


class HelpButton(QWidget):
    def __init__(self, about: str):
        super().__init__()
        self.about, self.text = about, []
        r = QHBoxLayout(self)
        r.setContentsMargins(0, 0, 0, 0)
        self.b = button("?", self._show, "help", f"About {about}")
        self.b.setFixedSize(18, 18)
        self.b.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        r.addWidget(self.b)

    def _show(self):
        p = HelpPopup(self.about, self.text, self)
        p.adjustSize()
        at = self.mapToGlobal(QPoint(self.width() - p.width(), self.height() + 4))
        p.move(at)
        p.show()


class Group(QWidget):
    """A group of the tab: its title and "?", its content, with a line above it unless it is the first."""

    def __init__(self, title: str):
        super().__init__()
        v = QVBoxLayout(self)
        v.setContentsMargins(0, 0, 0, 0)
        v.setSpacing(8)
        self.rule = QFrame()
        self.rule.setObjectName("rule")
        self.rule.setFixedHeight(1)
        self.title = QLabel(title)
        self.title.setStyleSheet("font-size: 15px; font-weight: 700;")
        self.help = HelpButton(title)
        self.help.hide()
        v.addWidget(self.rule)
        v.addWidget(hrow(self.title, "stretch", self.help))
        self.group_box = v

    def add(self, *widgets):
        for w in widgets:
            self.group_box.addWidget(w)

    def set_first(self, first: bool):
        self.rule.setVisible(not first)

    def set_help(self, text: list):
        self.help.text = text
        self.help.setVisible(bool(text))


class _CardHead(QFrame):
    def __init__(self, card: "Card"):
        super().__init__()
        self.card = card
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFocusPolicy(Qt.FocusPolicy.TabFocus)
        self.setAccessibleName(CARD_TITLES[card.name])

    def mousePressEvent(self, e):
        if e.button() == Qt.MouseButton.LeftButton:
            self.card.toggle()

    def keyPressEvent(self, e):
        if e.key() in (Qt.Key.Key_Space, Qt.Key.Key_Return, Qt.Key.Key_Enter):
            self.card.toggle()
        else:
            super().keyPressEvent(e)


class Card(QFrame):
    """A part of the tab that opens and closes with a click anywhere on its header. Which ones are open is remembered."""

    folded = Signal()   # opened or closed: how wide the tab must be can change

    def __init__(self, ws: Workspace, name: str, help: Optional[list] = None):
        super().__init__()
        self.ws, self.name = ws, name
        self.setProperty("card", True)
        v = QVBoxLayout(self)
        v.setContentsMargins(0, 0, 0, 0)
        v.setSpacing(0)
        self.head = _CardHead(self)
        hv = QVBoxLayout(self.head)
        hv.setContentsMargins(10, 8, 10, 8)
        hv.setSpacing(2)
        title = QLabel(CARD_TITLES[name])
        title.setTextFormat(Qt.TextFormat.PlainText)
        title.setStyleSheet("font-weight: 600;")
        self.arrow = QLabel()
        self.help = HelpButton(CARD_TITLES[name])
        hv.addWidget(hrow(title, "stretch", self.help, self.arrow))
        self.problem = label("", "warn")
        self.summary = label("", "caption")
        hv.addWidget(self.problem)
        hv.addWidget(self.summary)
        v.addWidget(self.head)
        self.content = QWidget()
        self.box = QVBoxLayout(self.content)
        self.box.setContentsMargins(10, 2, 10, 10)
        self.box.setSpacing(8)
        v.addWidget(self.content)
        self._said = ("", "", "")
        self.set_help(help or [])
        self.is_open = name in open_cards(ws.settings)
        self._show()

    def add(self, *widgets):
        for w in widgets:
            self.box.addWidget(w)

    def set_help(self, text: list):
        self.help.text = text
        self._show_help()

    def _show_help(self):
        self.help.setVisible(bool(self.help.text) and getattr(self, "is_open", False))

    def say(self, summary: str, problem: Optional[str] = None, note: Optional[str] = None):
        """What the closed card says: how things stand (or what the last command here had to say), and what is wrong."""
        self._said = (summary, problem or "", note or "")
        self._show()

    def _show(self):
        summary, problem, note = self._said
        self.arrow.setPixmap(icons.icon("chevron_down" if self.is_open else "chevron_right").pixmap(12, 12))
        self.content.setVisible(self.is_open)
        self.problem.setText(problem)
        self.problem.setVisible(bool(problem) and not self.is_open)
        self.summary.setText(note or summary)
        self.summary.setVisible(bool(note or summary) and not self.is_open)
        self._show_help()

    def set_open(self, on: bool, remember: bool = True):
        if on == self.is_open:
            return
        self.is_open = on
        if remember:
            s = self.ws.settings
            s.setValue(CARDS_KEY, ",".join(sorted(open_cards(s) | {self.name} if on else open_cards(s) - {self.name})))
        self._show()
        self.folded.emit()

    def toggle(self):
        self.set_open(not self.is_open)


def _wrapping(box: QCheckBox) -> QWidget:
    """A check box whose words can take several lines (Qt's own can't): the box and a label that a click on switches too."""
    text = label("", "")
    text.setWordWrap(True)
    text.setToolTip(box.toolTip())
    text.mousePressEvent = lambda e: box.click()
    w = hrow(box, text, grow=1)
    w.layout().setSpacing(0)   # the box has its own room before the words
    w.layout().setAlignment(box, Qt.AlignmentFlag.AlignTop)
    w.box, w.text = box, text
    return w


def _set_wrapping(w: QWidget, text: str, on: bool):
    w.text.setText(text)
    w.box.setAccessibleName(text)
    w.box.blockSignals(True)
    w.box.setChecked(on)
    w.box.blockSignals(False)


# ---------------------------------------------------------------------------------------------------- the closed cards' summaries


def contrast_summary(ws: Workspace) -> str:
    """"Auto range, inverted", "Range 13–174, gamma 1.20", for the chosen gel."""
    d, s = ws.active_display, ws.value_scale

    def same(r) -> bool:
        return abs(d.black - r[0]) < 1e-6 and abs(d.white - r[1]) < 1e-6
    stats = ws.gel_stats
    if ws.active_strip is None and ws.project.view_enhance:
        parts = ["Auto contrast on screen"]
    elif ws.active_is_color and not d.channels.is_empty:
        parts = ["Own range for each channel"]
    elif same((0.0, 1.0)):
        parts = ["Full range"]
    elif stats is not None and same(stats.auto):
        parts = ["Auto range"]
    else:
        lo, hi = d.range_in(s)
        parts = [f"Range {s.format(lo)}–{s.format(hi)}"]
    if d.gamma != 1:
        parts.append(f"gamma {d.gamma:.2f}")
    if d.invert:
        parts.append("inverted")
    return ", ".join(parts)


def rotation_summary(ws: Workspace) -> str:
    """"4.9°, flipped", "Quarter turn clockwise", "Not rotated", for the chosen gel."""
    k, p = ws.active_strip, ws.project
    turn = (p.turn if k is None else p.strips[k - 1].turn) % 4
    parts = [f"{ws.active_rotation:.2f}".rstrip("0").rstrip(".") + "°"] if abs(ws.active_rotation) >= 0.005 else []
    if turn:
        parts.append({1: "quarter turn clockwise", 2: "half turn", 3: "quarter turn counter-clockwise"}[turn])
    if ws.is_flipped(True) or ws.is_flipped(False):
        parts.append("flipped")
    text = ", ".join(parts) or "not rotated"
    return text[0].upper() + text[1:]


def pixels_summary(ws: Workspace) -> str:
    """Which gels keep their original pixels."""
    p, kept = ws.project, ws.pixels_kept
    if kept == "all":
        return "Kept for every gel" if p.strips else "Kept"
    if kept == "none":
        return "Not kept: every gel is adjusted" if p.strips else "Not kept: exports carry the adjustments"
    return f"Kept for {sum(p.is_strict(k) for k in p.stack_order)} of {len(p.stack_order)} gels"


def size_summary(ws: Workspace) -> str:
    """"3.2 in, 93 × 92 mm": the gel's width, then the whole page as it exports."""
    width, lay = f"{ws.project.style.gel_width_in:.1f} in", ws.export_layout
    return width if ws.working is None or lay is None else f"{width}, {lay.size[0] / 72 * 25.4:.0f} × {lay.size[1] / 72 * 25.4:.0f} mm"


def align_summary(ws: Workspace) -> str:
    """"Shift 12.5 px, stretch 2.5%" for the chosen gel, and that it is linked."""
    p, k = ws.project, ws.active_strip
    if k is not None:
        shift, scale = p.effective_alignment(k)
        stretch = round((scale - 1) * 100, 2)
        parts = [f"Shift {format_size(round(shift, 2))} px"] + ([f"stretch {format_size(stretch)}%"] if stretch else [])
    elif p.is_side_by_side:
        parts = [f"The others line up with {ws.active_name}"]
    else:
        parts = [f"Shift {format_size(round(ws.active_shift, 2))} px"]
    if links.group_of(p, k) is not None:
        parts.append("linked")
    return ", ".join(parts)


def line_summary(p: GelProject) -> str:
    """"Black, 1 pt": the line between gels."""
    c = p.separator
    name = {"black": "Black", "white": "White"}.get(c) or "#%02x%02x%02x" % separator_rgb(c)
    return f"{name}, {format_size(round(p.effective_separator_width, 2))} pt"


# ---------------------------------------------------------------------------------------------------- the gels


class _GelList(QListWidget):
    """The gels top to bottom: a click chooses one, a drag moves it to another place."""

    def __init__(self, ws: Workspace):
        super().__init__()
        self.ws = ws
        self.setDragDropMode(QAbstractItemView.DragDropMode.InternalMove)
        self.setDefaultDropAction(Qt.DropAction.MoveAction)
        self.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        self.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.itemClicked.connect(lambda it: ws.choose_gel(ws.project.stack_order[self.row(it)]))
        self.itemDoubleClicked.connect(lambda it: ws.show_gel(ws.project.stack_order[self.row(it)]))   # that gel on its own
        self.model().rowsMoved.connect(self._moved)

    def keyPressEvent(self, e):
        super().keyPressEvent(e)
        if e.key() in (Qt.Key.Key_Up, Qt.Key.Key_Down, Qt.Key.Key_Home, Qt.Key.Key_End):   # the arrows choose, as a click does
            order = self.ws.project.stack_order
            if 0 <= self.currentRow() < len(order):
                self.ws.choose_gel(order[self.currentRow()])

    def _moved(self, _parent, start, _end, _dest, row):
        # the list moved its row already; the project follows once Qt is done with the drop
        to = row - 1 if row > start else row
        if to != start:
            QTimer.singleShot(0, lambda: self.ws.move_gel(start, to))


class GelsSection(Group):
    """The gels in the figure, top to bottom: which one the Figure tab acts on, adding, ordering and removing gels,
    and lining each one's lanes up under the lanes of the gel that has them."""

    def __init__(self, ws: Workspace):
        super().__init__("Gels")
        self.ws = ws
        self.single_name = QLabel()
        self.single = hrow(self.single_name, "stretch",
                           button("Add Gel…", self._add, tip="Another gel, or the other pieces of a cut membrane, to stack under this one"))
        self.list = _GelList(ws)
        self.up = button("↑", lambda: self._move(-1), tip="Move the chosen gel up")
        self.down = button("↓", lambda: self._move(1), tip="Move the chosen gel down")
        self.remove = button("Remove", ws.remove_active_gel, tip="Take the chosen gel out of the figure, with its ticks and names")
        self.buttons = hrow(button("Add Gel…", self._add, tip="More gels, or the other pieces of a cut membrane, at the bottom of the stack"),
                            "stretch", self.up, self.down)
        # its own row: the one above has no room left in the inspector's width
        self.overlay_button = button("Add Overlay…", self._add_overlay)
        self.overlay_row = hrow(self.overlay_button, "stretch", self.remove)
        self.list_caption = label("Click to choose, double-click to open, drag to reorder.", "caption")
        # the line between gels: black or white by a click, or any color by its hex (neither segment is lit for another color)
        self.line = Segmented([("black", "Black"), ("white", "White")])
        self.line.chosen.connect(lambda c: ws.set_separator(c))
        self.hex = QLineEdit()
        self.hex.setPlaceholderText("#000000")
        fit_width(self.hex, "#000000", floor=84)
        self.hex.setToolTip("The color of the line as #RRGGBB (RRGGBB and #RGB work too). Gray figures use its brightness.")
        self.hex.editingFinished.connect(self._hex_typed)
        self.thick = QDoubleSpinBox()
        self.thick.setRange(*GelProject.SEPARATOR_WIDTHS)
        self.thick.setDecimals(2)
        self.thick.setSingleStep(0.25)
        self.thick.setSuffix(" pt")
        self.thick.setKeyboardTracking(False)
        self.thick.setToolTip("How thick the line between gels is, 0.25 to 10 points. Until you set it, it is as thick as "
                              "the Lines width.")
        self.thick.valueChanged.connect(lambda v: ws.set_separator_width(v)
                                        if abs(v - ws.project.effective_separator_width) > 1e-9 else None)
        self.match = button("Match lines", lambda: ws.set_separator_width(None),
                            tip="Make the line as thick as the figure's other lines again (Lines, under Size & lines), and follow them")
        self.arrangement = Segmented([("top_to_bottom", "Top to bottom"), ("side_by_side", "Side by side")])
        self.arrangement.chosen.connect(lambda a: ws.set_arrangement(a))
        self.arrangement_row = hrow(QLabel("Arrangement"), self.arrangement, "stretch", spacing=4)
        self.arrangement_row.setToolTip("Stack the gels, or put them next to each other, left to right in this order, each with "
                                        "its own lanes. Lanes are numbered across all of them. Each gel's shift and stretch "
                                        "start over when this changes.")
        self.line_card = Card(ws, "line", ["The line between stacked gels, in the figure and in every export. Gray figures use the color's brightness.",
                                           "Until you set Thickness, it is as thick as the figure's other lines (Lines, under Size & lines). "
                                           "Match lines goes back to that."])
        self.line_card.add(hrow(self.line, self.hex, "stretch"), hrow(QLabel("Thickness"), self.thick, "stretch", self.match))
        self.problem = label("", "warn")   # a gel whose image can't be read
        self.own = QCheckBox("Own ladder")
        self.own.setToolTip(OWN_LADDER_HELP)
        self.own.toggled.connect(lambda v: ws.set_own_ladder(v) if v != ws.project.has_own_ladder(ws.active_strip) else None)
        self.file = label("", "caption")
        self.made = label("", "caption")   # where an overlay gel came from (GelProject.overlay_sentence)
        # the overlay and its two scans are one membrane: one switch makes them share their crop and rotation
        self.link = QCheckBox()
        self.link.setToolTip(links.LINK_HELP)
        self.link.toggled.connect(self._link_toggled)
        # two channels of one scan (700 and 800) without an overlay, and, when there are several gels of that size, which one
        self.same = QCheckBox()
        self.same.setToolTip(links.SAME_SCAN_HELP)
        self.same.toggled.connect(self._same_toggled)
        self.same_text = _wrapping(self.same)
        self.link_text = _wrapping(self.link)
        self.same_caption = label("", "caption")   # which way it copies
        self.same_pick = QComboBox()
        self.same_pick.setToolTip("The gel that is the other channel of this scan")
        self.same_pick.activated.connect(self._same_picked)
        self.same_pick_row = hrow(self.same_pick, "stretch")
        self.link_note = label("", "warn")
        self.auto = button("Auto-align", ws.auto_align, tip="Finds this gel's lanes and lines them up under the lane dividers")
        self.back = button("←", lambda: ws.nudge_active_gel_rows(-1) if ws.project.is_side_by_side else ws.nudge_active_gel(-1),
                           tip="Move the gel 1 px left (← with nothing selected; Shift for 10 px)")
        self.forth = button("→", lambda: ws.nudge_active_gel_rows(1) if ws.project.is_side_by_side else ws.nudge_active_gel(1),
                            tip="Move the gel 1 px right (→ with nothing selected; Shift for 10 px)")
        self.align_row = hrow(self.auto, "stretch", self.back, self.forth)
        self.shift = FitDoubleSpinBox()
        self.shift.samples = ("-1234.56 px",)   # a big scan, shifted; Qt would size it for the widest of ±100000.00
        self.shift.setRange(-100000, 100000)
        self.shift.setDecimals(2)
        self.shift.setSuffix(" px")
        self.shift.setButtonSymbols(QDoubleSpinBox.ButtonSymbols.NoButtons)
        self.shift.setToolTip("x in this gel = stretch × x in the figure + shift. No other gel moves; the gel with the lanes "
                              "takes its lane dividers, labels, ticks and names with it.")
        self.shift.editingFinished.connect(lambda: self._set_shift())
        self.stretch = FitDoubleSpinBox()
        self.stretch.samples = ("-99.99 %", "199.99 %")
        self.stretch.setRange(-99, 9900)
        self.stretch.setDecimals(2)
        self.stretch.setSuffix(" %")
        self.stretch.setButtonSymbols(QDoubleSpinBox.ButtonSymbols.NoButtons)
        self.stretch.setToolTip("How much wider this gel's lanes are than the gel with the lanes, in percent")
        self.stretch.editingFinished.connect(lambda: self._set_stretch())
        self.shift_label = QLabel("Shift")
        self.fields = hrow(self.shift_label, self.shift, "stretch", QLabel("Stretch"), self.stretch, spacing=4)
        self.note = label("", "caption")
        self.strict_note = label("Stretch is off while this gel keeps its original pixels.", "caption")
        self.align_all = hrow(button("Auto-align All", ws.auto_align_all,
                                     tip="Lines every other gel up under this gel's lane dividers"), "stretch")
        self.align_card = Card(ws, "align")
        self.inverted = label("", "warn")
        self.align_card.add(self.file, self.made, self.inverted, self.link_text, self.same_text, self.same_caption, self.same_pick_row, self.link_note, self.align_row,
                            self.fields, self.align_all, self.note, self.strict_note)
        self.add(self.problem, self.single, self.list, self.list_caption, self.arrangement_row, self.buttons, self.overlay_row, self.own,
                 self.align_card, self.line_card)
        self._rows = None

    def _add(self):
        self.window().add_gel_dialog()

    def _add_overlay(self):
        self.window().add_overlay_dialog()

    def _move(self, d: int):
        place = self.ws.project.position_of(self.ws.active_strip)
        self.ws.move_gel(place, place + d)

    # linked gels

    def _link_toggled(self, on: bool):
        k = self.ws.active_strip
        if k is not None:
            self.ws.set_linked(on, k)

    def _same_scan(self):
        """(the gels the chosen one can be the same scan as, the one it is linked with as (gel,) or None, the one the switch is about)."""
        ws, p, g = self.ws, self.ws.project, self.ws.active_strip
        choices = ws.same_scan_candidates(g)
        linked = links.same_scan_linked(p, g)
        group = links.group_of(p, g)
        if not choices or (linked is None and group is not None and group.overlay is not None):   # an overlay's own switch governs it
            return [], None, None
        picked = ws.same_scan_pick.get(self._image(g))
        other = linked[0] if linked else next((c for c in choices if self._image(c) == picked), choices[0])
        return choices, linked, other

    def _image(self, g: Optional[int]) -> str:
        p = self.ws.project
        return p.image if g is None else p.strips[g - 1].image

    def _same_toggled(self, on: bool):
        choices, _linked, other = self._same_scan()
        if choices:
            self.ws.set_same_scan(self.ws.active_strip, (other,) if on else None)
            self.refresh()   # (refused: the switch goes back)

    def _same_picked(self, i: int):
        choices, linked, _other = self._same_scan()
        if not 0 <= i < len(choices):
            return
        if linked is not None:
            self.ws.set_same_scan(self.ws.active_strip, (choices[i],))
        else:
            self.ws.same_scan_pick[self._image(self.ws.active_strip)] = self._image(choices[i])
        self.refresh()

    def _refresh_links(self, p: GelProject, k: Optional[int]):
        ws = self.ws
        title = links.link_title(p, k) if k is not None else None
        self.link_text.setVisible(title is not None)
        if title is not None:
            _set_wrapping(self.link_text, title, p.strips[k - 1].overlay is not None and p.strips[k - 1].overlay.linked)
        choices, linked, other = self._same_scan()
        self.same_text.setVisible(bool(choices))
        self.same_caption.setVisible(bool(choices))
        self.same_pick_row.setVisible(len(choices) > 1)
        if choices:
            _set_wrapping(self.same_text, links.same_scan_title(p, other), linked is not None)
            self.same_caption.setText(links.same_scan_copy_note(p, k, other))
            self.same_pick.blockSignals(True)
            self.same_pick.clear()
            self.same_pick.addItems([ws.gel_name(c) for c in choices])
            self.same_pick.setCurrentIndex(choices.index(other))
            self.same_pick.blockSignals(False)
        self.link_note.setText(ws.link_note or "")
        self.link_note.setVisible(bool(ws.link_note))

    def _hex_typed(self):
        c = parse_separator(self.hex.text())
        if c is not None:
            self.ws.set_separator(c)
        self.hex.setText(self._hex_of(self.ws.project.separator))   # as it was normalized, or what it was

    @staticmethod
    def _hex_of(color: str) -> str:
        return "#%02x%02x%02x" % separator_rgb(color)

    def _set_shift(self):
        if differs(self.shift, self.ws.active_shift):
            self.ws.set_shift(self.shift.value())

    def _set_stretch(self):
        k = self.ws.active_strip
        if k is not None and differs(self.stretch, (self.ws.project.effective_alignment(k)[1] - 1) * 100):
            self.ws.set_scale(1 + self.stretch.value() / 100)

    def refresh(self):
        ws, p = self.ws, self.ws.project
        several = bool(p.strips)
        self.single.setVisible(not several)
        for w in (self.list, self.buttons, self.overlay_row, self.arrangement_row, self.list_caption, self.own, self.align_card, self.line_card):
            w.setVisible(several)
        self.set_help(GELS_HELP if several else ONE_GEL_HELP)
        side = p.is_side_by_side
        self.arrangement.set(p.arrangement)
        self.line.set(p.separator if p.separator in ("black", "white") else "")
        if not self.hex.hasFocus():
            self.hex.setText(self._hex_of(p.separator))
        self.thick.blockSignals(True)
        if not self.thick.hasFocus():
            self.thick.setValue(p.effective_separator_width)
        self.thick.blockSignals(False)
        self.match.setEnabled(p.separator_width is not None)
        self.single_name.setText(p.image)
        problem = ws.unreadable_gel
        self.problem.setText(problem or "")
        self.problem.setVisible(bool(problem))
        if not several:
            return
        order = p.stack_order
        sentences = [p.overlay_sentence(k) if k is not None else None for k in order]
        linked = [links.link_note(p, k) for k in order]
        broken = [ws.gel_size(k) is None for k in order]
        rows = [f"Gel {n + 1}   {p.image if k is None else p.strips[k - 1].image}" + ("   LANES" if k is None else "")
                + ("   R+G" if sentences[n] else "") + ("   linked" if linked[n] else "") + ("   ⚠" if broken[n] else "")
                for n, k in enumerate(order)]
        tips = ["\n".join(x for x in (sentences[n], linked[n], LANES_TAG_HELP[p.is_side_by_side] if k is None else None) if x)
                for n, k in enumerate(order)]
        shown = (rows, tips)
        if shown != self._rows:
            self._rows = shown
            self.list.blockSignals(True)
            self.list.clear()
            self.list.addItems(rows)
            for n, text in enumerate(tips):
                self.list.item(n).setToolTip(text)   # what its tags mean
            self.list.blockSignals(False)
            self.list.setFixedHeight(self.list.sizeHintForRow(0) * len(rows) + 2 * self.list.frameWidth() + 4)
        k = ws.active_strip
        place = p.position_of(k)
        self.list.blockSignals(True)
        self.list.setCurrentRow(place)
        self.list.blockSignals(False)
        name = ws.active_name
        for b, text, tip, on in ((self.up, "←" if side else "↑", "left" if side else "up", place > 0),
                                 (self.down, "→" if side else "↓", "right" if side else "down", place < len(order) - 1)):
            b.setText(text)
            b.setToolTip(f"Move {name} {tip}")
            b.setEnabled(on)
        self.remove.setVisible(k is not None)
        can = ws.can_add_overlay
        self.overlay_button.setEnabled(can)
        self.overlay_button.setToolTip("Two gray scans of the same size as one color gel, red and green, on the same lanes" if can
                                       else "Needs two gray gels of the same size")
        self.own.blockSignals(True)
        self.own.setChecked(p.has_own_ladder(k))
        self.own.blockSignals(False)
        one_scan = links.group_of(p, k) is not None
        self.own.setEnabled(place > 0 and not one_scan)   # the top gel starts the ladder, and gels of one scan each have the whole of it
        self.own.setToolTip("Gels linked as one scan always have the same ladder, each from the top." if one_scan else OWN_LADDER_HELP)
        chosen = k is not None
        self._refresh_links(p, k)
        self.file.setVisible(chosen)
        made = p.overlay_sentence(k) if chosen else None
        self.made.setText(made or "")
        self.made.setVisible(bool(made))
        for w in (self.align_row, self.fields):   # the gel with the lanes moves too (its dividers, labels, ticks and names with it)
            w.setVisible(chosen or not side)   # side by side it is what the others are placed against, so it stays put
        self.auto.setVisible(chosen)
        self.align_all.setVisible(not chosen)
        self.strict_note.setVisible(chosen and p.is_strict(k))
        self.back.setText("↑" if side else "←")
        self.forth.setText("↓" if side else "→")
        self.back.setToolTip("Move the gel 1 px up (↑ with nothing selected; Shift for 10 px)" if side else
                             "Move the gel 1 px left (← with nothing selected; Shift for 10 px)")
        self.forth.setToolTip("Move the gel 1 px down (↓ with nothing selected; Shift for 10 px)" if side else
                              "Move the gel 1 px right (→ with nothing selected; Shift for 10 px)")
        self.auto.setToolTip("Lines this gel up vertically with the gel with the lanes: by the ladder bands both have, else by their tops"
                             if side else "Finds this gel's lanes and lines them up under the lane dividers")
        self.align_all.setToolTip("Lines every other gel up vertically with this gel, by the ladder bands both have, else by their tops"
                                  if side else "Lines every other gel up under this gel's lane dividers")
        self.shift_label.setToolTip("Up and down" if side else "Left and right")
        self.shift.setToolTip("y in this gel = stretch × y in the gel with the lanes + shift. A positive shift moves the gel up. "
                              "No other gel moves." if side else
                              "x in this gel = stretch × x in the figure + shift. No other gel moves; the gel with the lanes "
                              "takes its lane dividers, labels, ticks and names with it.")
        shift, scale = (p.effective_alignment(k) if chosen else (p.effective_main_shift, 1.0))
        self.shift.blockSignals(True)
        self.shift.setDecimals(2 if chosen and not p.is_strict(k) else 0)   # whole pixels for a gel that keeps its pixels
        self.shift.blockSignals(False)
        for f, v in ((self.shift, shift), (self.stretch, (scale - 1) * 100)):
            if not f.hasFocus():
                f.blockSignals(True)
                f.setValue(v)
                f.blockSignals(False)
        self.stretch.setEnabled(chosen and not p.is_strict(k))
        self.stretch.setToolTip(("How much taller this gel is stretched than the gel with the lanes, in percent" if side else
                                 "How much wider this gel's lanes are than the gel with the lanes, in percent") if chosen else
                                "Stretch is for the other gels: the gel with the lanes is the one they line up with")
        if chosen:
            w, h = ws.active_size
            self.file.setText(f"{p.strips[k - 1].image} · {w} × {h} px" if w else f"{p.strips[k - 1].image}")
            self.note.setText(ws.align_note or ("Drag the gel up or down in the figure, or Auto-align." if side else
                                                "Drag the gel sideways in the figure, or Auto-align."))
            self.align_card.set_help([ALIGN_HELP["side"] if side else ALIGN_HELP["stack"],
                                      "Stretch needs Keep original pixels off for this gel: stretching resamples it."])
        else:
            self.note.setText(ws.align_note or ("The other gels are placed against this one." if side else
                                                "Every gel uses this gel's lane dividers."))
            self.align_card.set_help([ALIGN_HELP["side_lanes"] if side else ALIGN_HELP["stack_lanes"]])
        self.note.setVisible(True)
        inverted = overlay_note(p, k)   # an overlay that shows a scan inverted
        self.inverted.setText(inverted or "")
        self.inverted.setVisible(bool(inverted))
        problems = [x for x in (ws.active_problem, inverted, ws.link_note) if x]
        self.align_card.say(align_summary(ws), " ".join(problems), ws.align_note)
        self.line_card.say(line_summary(p))


# ---------------------------------------------------------------------------------------------------- the image and the whole figure


KEEPS_TEXT = ("Kept: the figure carries the original values, bit depth and color space, never resampled. Rotation and fill are "
              "off, crop only selects pixels, and brightness & contrast change the screen only.")
ADJUSTED_TEXT = ("Not kept: rotation, fill, and brightness & contrast change the exported pixels, and exports record exactly what was "
                 "done.")


class _KeepRows(QWidget):
    """Original pixels with several gels: one row for each, in stack order (the one with the lanes tagged), each with its own
    Keep original pixels switch, whichever gel is chosen. A click on a gel's name chooses it. Under a row: why
    the gels that keep theirs can't be exported untouched."""

    def __init__(self, ws: Workspace):
        super().__init__()
        self.ws = ws
        v = QVBoxLayout(self)
        v.setContentsMargins(0, 0, 0, 0)
        v.setSpacing(6)
        head = QLabel("Keep original pixels")
        head.setStyleSheet("font-weight: 600;")
        v.addWidget(head)
        self.box = QVBoxLayout()
        self.box.setSpacing(6)
        v.addLayout(self.box)
        self._sig = None
        self.rows: list[dict] = []   # per gel: strip number, card, lock, switch, notes

    def _build(self, order):
        clear_layout(self.box)
        self.rows = []
        for n, k in enumerate(order):
            card = QFrame()
            card.setProperty("card", True)
            cv = QVBoxLayout(card)
            cv.setContentsMargins(8, 5, 8, 5)
            cv.setSpacing(3)
            lock = QLabel()
            name = button(f"Gel {n + 1}", lambda _=False, k=k: self.ws.choose_gel(k), "link", "Choose this gel")
            name.setStyleSheet("font-weight: 600;")
            switch = QCheckBox()
            switch.setToolTip(f"Keep original pixels for Gel {n + 1}. {KEEP_HELP}")
            switch.toggled.connect(lambda on, k=k: self.ws.set_strict(on, strip=k) if on != self.ws.project.is_strict(k) else None)
            tag = QLabel("LANES")
            tag.setStyleSheet(f"font-size: 9px; font-weight: 700; padding: 1px 5px; border-radius: 7px; "
                              f"background: {theme.ACCENT}; color: white;")
            tag.setToolTip(LANES_TAG_HELP[self.ws.project.is_side_by_side])
            cv.addWidget(hrow(lock, name, tag, "stretch", switch))
            tag.setVisible(k is None)   # (once it is in its row: shown before that, it would be a window of its own)
            problem = label("", "warn")   # said under the gel it is about
            cv.addWidget(problem)
            self.box.addWidget(card)
            self.rows.append({"k": k, "card": card, "lock": lock, "switch": switch, "problem": problem})

    def refresh(self):
        ws, p = self.ws, self.ws.project
        order = p.stack_order
        if tuple(order) != self._sig:
            self._sig = tuple(order)
            self._build(order)
        problem = ws.strict_problem_detail
        for r in self.rows:
            k = r["k"]
            on, chosen = p.is_strict(k), ws.active_strip == k
            r["lock"].setText("🔒" if on else "🔓")
            r["switch"].blockSignals(True)
            r["switch"].setChecked(on)
            r["switch"].blockSignals(False)
            if bool(r["card"].property("chosen")) != chosen:
                r["card"].setProperty("chosen", chosen)
                r["card"].style().unpolish(r["card"])
                r["card"].style().polish(r["card"])
            says = problem is not None and problem[0] == k
            r["problem"].setText(cant_export(problem[1]) if says else "")
            r["problem"].setVisible(says)


def cant_export(why: str) -> str:
    return f"Can't export untouched: {why}. Turn off Keep original pixels for a gel to export."


class FigurePanel(Panel):
    FONTS = ["Arial", "Helvetica", "Helvetica Neue", "Avenir Next", "Myriad Pro", "Calibri", "Segoe UI", "Times New Roman"]

    def __init__(self, ws: Workspace):
        super().__init__(ws)
        self.cards: dict[str, Card] = {}
        self.gels = GelsSection(ws)
        self.image = Group("Image")
        self.whole = Group("Whole figure")
        self.kept_line = label("🔒 Pixels kept: brightness on screen only, rotation off", "caption")   # why some of what follows is gray
        self.kept_line.setToolTip("This gel keeps its original pixels. Switch it under Original pixels.")
        self.image.add(self.kept_line)
        self._contrast_card()
        self._crop_card()
        self._rotate_card()
        self._pixels_card()
        self._size_card()
        self._font_card()
        self.cards.update(align=self.gels.align_card, line=self.gels.line_card)
        self.image.add(*(self.cards[c] for c in ("contrast", "crop", "rotate", "pixels")))
        self.whole.add(self.cards["size"], self.cards["font"])
        self.box.setSpacing(20)
        self._order = None
        self._arrange(False)
        self.box.addStretch(1)

    def _arrange(self, several: bool):
        """With several gels the list comes first, since everything under Image acts on the gel chosen in it. With one gel there is
        nothing to choose, so its image comes first."""
        order = [self.gels, self.image, self.whole] if several else [self.image, self.gels, self.whole]
        if order == self._order:
            return
        self._order = order
        for i, g in enumerate(order):
            self.box.removeWidget(g)
            self.box.insertWidget(i, g)
            g.set_first(i == 0)

    def _card(self, name: str, help: Optional[list] = None) -> Card:
        self.cards[name] = Card(self.ws, name, help)
        return self.cards[name]

    def _contrast_card(self):
        ws, c = self.ws, self._card("contrast")
        # a color gel's channel picker, and what the levels below act on
        self.channel = Segmented([(key, title) for key, title, _i in CONTRAST_CHANNELS])
        self.channel.setToolTip("Which channel the levels below set. Gamma and Invert are shared by all channels.")
        self.channel.chosen.connect(self._choose_channel)
        self.channel_caption = label("", "caption")
        self.unreadable = label("", "warn")
        self.hist = Histogram()
        self.axis_lo, self.axis_hi = label("", "caption"), label("", "caption")
        c.add(self.unreadable, self.channel, self.channel_caption, self.hist, hrow(self.axis_lo, "stretch", self.axis_hi))
        self.min_row = self._value_row(c, "Minimum", lambda v, live: self._set_min(v, live))
        self.max_row = self._value_row(c, "Maximum", lambda v, live: self._set_max(v, live))
        self.bright = DragSlider("Brightness", -1, 1, 0.01, "%+.2f",
                                 lambda v, live: ws.change_contrast(lambda d: d.set_brightness(v, self._data()), live),
                                 ws.end_contrast_change)
        self.contrast = DragSlider("Contrast", -1, 1, 0.01, "%+.2f",
                                   lambda v, live: ws.change_contrast(lambda d: d.set_contrast(v, self._data()), live),
                                   ws.end_contrast_change)
        self.imagej = button("ImageJ", ws.use_imagej_range, tip="The display range ImageJ saved in this file")
        self.gamma = DragSlider("Gamma", 0.3, 3, 0.01, "%.2f",
                                lambda v, live: ws.change_contrast(lambda d: setattr(d, "gamma", v), live, levels=False),
                                ws.end_contrast_change)
        self.invert = QCheckBox("Invert")
        self.invert.toggled.connect(lambda v: ws.change_contrast(lambda d: setattr(d, "invert", v), levels=False)
                                    if v != ws.active_display.invert else None)
        self.enhance_note = hrow(label("Auto contrast from an earlier version is on.", "caption"), "stretch",
                                 button("Turn Off", lambda: ws.set_view_enhance(False)))
        self.bc_caption = label("", "caption")
        self.use_in_exports = button("Use in Exports…", ws.request_contrast_for_export,
                                     tip="Turns off Keep original pixels for this gel so exports show this range; each file records it")
        self.bands_dark = QCheckBox("Bands are dark on light")
        self.bands_dark.setToolTip("Which way the bands go. Used for snapping, for lining gels up and finding bands, and for the sign of the "
                                   "signals in Measure: with the wrong setting they come out negative. The picture stays as it is.")
        self.bands_dark.toggled.connect(lambda v: ws.set_bands_dark(v) if v != ws.active_display.bands_dark else None)
        c.add(self.bright, self.contrast,
              hrow(button("Auto", ws.auto_contrast, tip="The darkest 0.1% of the gel to black, the brightest 0.1% to white"),
                   button("Reset", ws.reset_contrast, tip="The image's own range"), self.imagej, "stretch"),
              self.gamma, self.invert, self.enhance_note, self.bc_caption, hrow(self.use_in_exports, "stretch"), self.bands_dark)

    def _crop_card(self):
        ws, c = self.ws, self._card("crop")
        self.edit_crop = button("Edit Crop", lambda: ws.set_tool("crop"))
        self.fit_lanes = button("Fit to Lanes", ws.fit_crop_to_lanes)
        self.crop_buttons = hrow(self.edit_crop, self.fit_lanes, button("Reset", ws.reset_crop), "stretch")
        self.crop_caption = label("", "caption")
        c.add(self.crop_buttons, self.crop_caption)

    def _rotate_card(self):
        ws, c = self.ws, self._card("rotate")
        self.reset_rot = button("Reset", lambda: ws.set_rotation(0))
        self.angle = QDoubleSpinBox()
        self.angle.setRange(-45, 45)
        self.angle.setSingleStep(0.1)
        self.angle.setDecimals(2)
        self.angle.setSuffix("°")
        self.angle.setToolTip("↑ ↓ turn 0.1°. Positive turns counter-clockwise.")
        # live: the picture turns at once (the last exact one, turned), the exact pixels come when you stop
        self.angle.valueChanged.connect(lambda v: ws.live_rotation(v) if abs(v - ws.active_rotation) > 1e-9 else None)
        self.angle.editingFinished.connect(lambda: ws.end_rotation())
        self.angle_slider = QSlider(Qt.Orientation.Horizontal)
        self.angle_slider.setRange(-100, 100)   # tenths of a degree, -10 to 10
        self.angle_slider.setToolTip("Drag to turn: the picture follows at once, the exact pixels are made when you let go.")
        self.angle_slider.valueChanged.connect(lambda v: ws.live_rotation(v / 10) if abs(v / 10 - ws.active_rotation) > 1e-9 else None)
        self.angle_slider.sliderReleased.connect(lambda: ws.end_rotation())
        self.rot_caption = label("Off while this gel keeps its original pixels.", "caption")
        self.link_note = label("", "warn")   # a rotation the linked gels couldn't follow
        lossless = "Lossless; this gel's crop, ticks and names start over"
        turn = hrow(QLabel("Turn"), "stretch",
                    button("⟲ 90°", lambda: ws.turn_active(3), tip="A quarter turn counter-clockwise. " + lossless),
                    button("180°", lambda: ws.turn_active(2),
                           tip="Half a turn, for a scan made upside down. Lossless; ticks and names turn with it"),
                    button("⟳ 90°", lambda: ws.turn_active(1), tip="A quarter turn clockwise. " + lossless))
        self.flip_buttons = {}
        for left_right, title, tip in (
                (True, "Flip Horizontally", "Mirror the gel left to right as shown, for a membrane turned over in the transfer. "
                                            "Lossless; marks go with the image"),
                (False, "Flip Vertically", "Mirror the gel top to bottom as shown. Lossless; marks go with the image")):
            b = button(title, lambda _=False, lr=left_right: ws.flip_active(lr), tip=f"{title}: {tip}")
            b.setCheckable(True)
            b.setAccessibleName(title)
            self.flip_buttons[left_right] = b
        rule = QFrame()
        rule.setObjectName("rule")
        rule.setFixedHeight(1)
        c.add(hrow(button("Straighten…", lambda: ws.set_tool("straighten"), tip="Drag along a band row or a lane edge; the image turns to level it"),
                   "stretch", self.reset_rot),
              hrow(QLabel("Angle"), "stretch", self.angle), self.angle_slider, self.rot_caption, self.link_note, turn,
              hrow(self.flip_buttons[True], self.flip_buttons[False], "stretch"), rule)
        self.fill = Segmented([("background", "Match gel"), ("white", "White"), ("custom", "Custom")])
        self.fill.chosen.connect(lambda k: ws.set_fill(k))
        self.fill_value = DragSlider("Gray", 0, 1, 0.01, "%.2f",
                                     lambda v, live: ws.live_fill(v) if live else ws.set_fill("custom", v),
                                     lambda: ws.end_gesture("Fill"))
        self.measured = label("", "caption")
        self.wedges = QCheckBox("Also paint the old gray wedges")
        self.wedges.setToolTip("Flat wedges left by an earlier rotation in the source file")
        self.wedges.toggled.connect(lambda v: ws.edit("Wedge Fill", lambda p: setattr(p, "fill_padding", v))
                                    if v != ws.project.fill_padding else None)
        self.fill_title = QLabel()
        self.fill_title.setStyleSheet("font-weight: 600;")
        c.add(self.fill_title, self.fill, self.fill_value, self.measured, self.wedges)

    def _pixels_card(self):
        ws, c = self.ws, self._card("pixels")
        self.strict = QCheckBox("🔒  Keep original pixels")
        self.strict.setToolTip("A scan keeps its original values, bit depth and color space, or is adjusted.")
        self.strict.toggled.connect(lambda v: ws.set_strict(v) if v != ws.active_strict else None)
        self.strict_caption = label("", "caption")
        self.keep_rows = _KeepRows(ws)   # with several gels: every gel's own switch
        c.add(self.strict, self.strict_caption, self.keep_rows)

    def _size_card(self):
        ws = self.ws
        c = self._card("size", ["Gel width is the gel's width on the page. The size under it is the whole exported page, labels and margins included.",
                                "85 mm and 180 mm are common one-column and two-column widths. They set the gel width so the whole figure is that "
                                "wide; text sizes stay as they are.",
                                "Lines is the width of the figure's lines and border, Ticks the length of the ladder's ticks."])
        self.gel_width = DragSlider("Gel width", *ws.GEL_WIDTHS, 0.1, "%.1f in",
                                    lambda v, live: self._style("gel_width_in", v, live), lambda: ws.end_gesture("Gel Width"))
        self.page_size = label("", "caption")
        self.page_size.setWordWrap(False)
        self.page_size.setToolTip("The whole exported page, labels and margins included")
        self.width_buttons = {}
        for mm, what in ((85, "one-column"), (180, "two-column")):
            self.width_buttons[mm] = button(f"{mm} mm", lambda _=False, mm=mm: ws.set_figure_width(mm),
                                            tip=f"A common {what} width. Sets the gel width so the whole figure is {mm} mm wide; text sizes "
                                                "stay as they are.")
        self.width_note = label("", "warn")
        self.lines = DragSlider("Lines", 0.25, 2, 0.05, "%.2f pt",
                                lambda v, live: self._style("line_width_pt", v, live), lambda: ws.end_gesture("Line Width"))
        self.ticks = DragSlider("Ticks", 1, 8, 0.5, "%.1f pt",
                                lambda v, live: self._style("tick_len_pt", v, live), lambda: ws.end_gesture("Tick Length"))
        self.border = QCheckBox("Border around the gel")
        self.border.toggled.connect(lambda v: ws.set_style("Border", lambda s: setattr(s, "border", v))
                                    if v != ws.project.style.border else None)
        c.add(self.gel_width, self.page_size, hrow(*self.width_buttons.values(), "stretch"), self.width_note, self.lines, self.ticks, self.border)

    def _font_card(self):
        ws = self.ws
        c = self._card("font", ["Sizes are in the Lanes and labels tab and under the text size button in the row of tools."])
        self.font = narrow(QComboBox())
        self._families = set(QFontDatabase.families())
        self.font.addItems([f for f in self.FONTS if f in self._families])
        self.font.activated.connect(lambda i: ws.set_style("Font", lambda s: setattr(s, "font", self.font.itemText(i))))
        c.add(self.font)

    def reveal(self, name: str) -> Card:
        """Opens a card for a tool or a command, in this window only (which cards start open is the user's), and gives it back, to be
        scrolled to."""
        card = self.cards[name]
        card.set_open(True, remember=False)
        return card

    def _style(self, key, v, live):
        if live:
            self.ws.live(lambda p: setattr(p.style, key, v))
        else:
            self.ws.set_style({"gel_width_in": "Gel Width", "line_width_pt": "Line Width", "tick_len_pt": "Tick Length"}[key], lambda s: setattr(s, key, v))

    def _value_row(self, card, title, change):
        w = QWidget()
        r = QHBoxLayout(w)
        r.setContentsMargins(0, 0, 0, 0)
        t = QLabel(title)
        fit_width(t, "Minimum", "Maximum", title, floor=78, chrome=0)
        s = QSlider(Qt.Orientation.Horizontal)
        s.setRange(0, 1000)
        f = FitDoubleSpinBox()
        f.setDecimals(0)
        f.samples = ("-65535", "65535")   # 16-bit; the range (set from the image's values) widens it only for bigger numbers
        f.setFixedWidth(84)
        f.setButtonSymbols(QDoubleSpinBox.ButtonSymbols.NoButtons)
        r.addWidget(t)
        r.addWidget(s, 1)
        r.addWidget(f)
        row = {"slider": s, "field": f, "axis": (0.0, 1.0), "setting": False, "shown": None}

        def moved(i):
            if row["setting"]:
                return
            a = row["axis"]
            change(a[0] + (a[1] - a[0]) * i / 1000, s.isSliderDown())

        def typed():
            # a field also finishes when you just click out of it: only a value you changed is an edit
            if row["shown"] is None or f.value() != row["shown"]:
                row["shown"] = f.value()
                change(f.value(), False)
        s.valueChanged.connect(moved)
        s.sliderReleased.connect(self.ws.end_contrast_change)
        f.editingFinished.connect(typed)
        card.add(w)
        return row

    def _choose_channel(self, key: str):
        self.ws.contrast_channel = key
        self.ws.view_changed.emit()

    def _data(self):
        st = self.ws.contrast_stats
        return st.range if st else (0.0, 1.0)

    def _set_min(self, v, live):
        s = self.ws.value_scale
        lo, hi = self.ws.contrast_display.range_in(s)   # the chosen gel's (or channel's) own range
        self.ws.change_contrast(lambda d: d.set_range(v, max(hi, v + 1 / s.max_value), s), live)

    def _set_max(self, v, live):
        s = self.ws.value_scale
        lo, hi = self.ws.contrast_display.range_in(s)
        self.ws.change_contrast(lambda d: d.set_range(min(lo, v - 1 / s.max_value), v, s), live)

    def refresh(self):
        ws, p = self.ws, self.ws.project
        several, k = bool(p.strips), ws.active_strip
        self._arrange(several)
        self.gels.refresh()
        self.image.title.setText(f"Image · {ws.active_name}" if several else "Image")
        strict = ws.active_strict   # the chosen gel's own setting
        self.kept_line.setVisible(strict)
        for w in (self.strict, self.strict_caption):   # one gel: the one switch; several: a row for each
            w.setVisible(not several)
        self.keep_rows.setVisible(several)
        if several:
            self.keep_rows.refresh()
        for cb, v in ((self.strict, strict), (self.invert, ws.active_display.invert), (self.wedges, p.fill_padding),
                      (self.bands_dark, ws.active_display.bands_dark), (self.border, p.style.border)):
            cb.blockSignals(True)
            cb.setChecked(v)
            cb.blockSignals(False)
        self.strict_caption.setText("Exports carry the scan's own values." if strict else "Exports carry your adjustments and say what was done.")
        problem = ws.strict_problem_detail if several else None
        self.cards["pixels"].say(pixels_summary(ws), cant_export(problem[1]) if problem else None)
        self.cards["pixels"].set_help([KEEPS_TEXT, ADJUSTED_TEXT] + ([
            "Each gel has its own setting. The gels that keep their pixels must be stored the same way (bit depth, color).",
            "A gel under another that keeps its pixels is lined up by whole pixels, never stretched. Turn it off to stretch this gel into line."]
            if several else []))
        self._refresh_contrast(strict)
        self._refresh_rotate(strict)
        self._refresh_crop()
        # the whole figure
        self.gel_width.set(p.style.gel_width_in)
        self.lines.set(p.style.line_width_pt)
        self.ticks.set(p.style.tick_len_pt)
        size, note = ws.figure_size_text, ws.figure_width_note
        self.page_size.setText(size or "")
        for b in self.width_buttons.values():
            b.setEnabled(size is not None)
        self.width_note.setText(note or "")
        self.width_note.setVisible(bool(note))
        self.cards["size"].say(size_summary(ws), note)
        if self.font.findText(p.style.font) < 0:   # one this computer doesn't have, or that isn't in the list
            self.font.addItem(p.style.font)
        self.font.setCurrentIndex(self.font.findText(p.style.font))
        self.cards["font"].say(p.style.font)

    def _refresh_contrast(self, strict: bool):
        ws, p = self.ws, self.ws.project
        why = ws.active_problem
        self.unreadable.setText(why or "")
        self.unreadable.setVisible(bool(why))
        st, s, d = ws.contrast_stats, ws.value_scale, ws.contrast_display
        color = ws.active_is_color
        for w in (self.channel, self.channel_caption):
            w.setVisible(color)
        if color:
            channel = ws.contrast_channel
            self.channel.set(channel)
            if channel != "all":
                self.channel_caption.setText(f"{channel.capitalize()} only: {ws.display_range_text()}")
            elif not ws.active_display.channels.is_empty:
                self.channel_caption.setText("Levels set here replace each channel's own range.")
            else:
                self.channel_caption.setText("")
            self.channel_caption.setVisible(bool(self.channel_caption.text()))
        if st is not None:
            a, z = s.value(st.range[0]), s.value(st.range[1])
            lo, hi = min(a, z), max(a, z)
            rmin, rmax = d.range_in(s)
            axis = (min(lo, rmin), max(hi, rmax, min(lo, rmin) + 1 / s.max_value))
            if self.min_row["slider"].isSliderDown() or self.max_row["slider"].isSliderDown():
                axis = self.min_row["axis"]   # the scale holds still while a handle is dragged, or the value runs ahead of it
            counts = list(reversed(st.counts)) if s.inverted else list(st.counts)
            self.hist.set(counts, (lo, hi), axis, ws.histogram_display, s)
            self.axis_lo.setText(s.format(axis[0]))
            self.axis_hi.setText(s.format(axis[1]))
            for row, v in ((self.min_row, rmin), (self.max_row, rmax)):
                row["axis"] = axis
                row["setting"] = True
                if not row["slider"].isSliderDown():
                    row["slider"].setValue(int(round((v - axis[0]) / max(axis[1] - axis[0], 1e-9) * 1000)))
                row["setting"] = False
                f = row["field"]
                f.blockSignals(True)
                # a range near the image's own values: Qt sizes the field for its widest number, and with ±1e9 the
                # value was pushed out of sight on Windows
                f.setRange(min(-s.max_value, v), max(2 * s.max_value, v))   # always holds the value itself
                f.setDecimals(0 if s.max_value > 1 else 3)
                f.setFixedWidth(max(84, f.sizeHint().width()))   # whatever this image's values need, never less
                if not f.hasFocus():
                    f.setValue(v)
                    row["shown"] = f.value()
                f.blockSignals(False)
            data = st.range
            self.bright.set(d.brightness(data))
            self.contrast.set(d.contrast(data))
        self.gamma.set(d.gamma)
        ij = ws.imagej_range
        self.imagej.setVisible(ij is not None)
        if ij:
            self.imagej.setText(f"ImageJ {s.format(ij[0])}–{s.format(ij[1])}")
        self.enhance_note.setVisible(p.view_enhance and ws.active_strip is None)
        self.bc_caption.setText("On screen only: exports keep the original values." if strict else
                                f"Exports use display range {ws.export_range_text()}.")
        self.use_in_exports.setVisible(strict)
        self.use_in_exports.setEnabled(not ws.active_display.is_identity)
        self.cards["contrast"].say("" if why else contrast_summary(ws), why)
        self.cards["contrast"].set_help([
            "As in ImageJ: Minimum and Maximum set the display range over the gel's histogram, and the blue line shows how the values are drawn. "
            "Auto takes the darkest 0.1% of the gel to black and the brightest 0.1% to white.",
            "While this gel keeps its original pixels this is on screen only, like ImageJ before Apply: exports keep the original values. Use in "
            "Exports… turns that off." if strict else "Exports use this range, and each file records it."]
            + (["Pick a channel to set its range alone. Levels set with All apply to all three channels and replace each channel's own range. "
                "Gamma and Invert apply to all channels."] if color else [])
            + ["Bands are dark on light says which way the bands go. It is used for snapping, for lining gels up and finding bands, and for the "
               "sign of the signals in Measure: with the wrong setting they come out negative. The picture stays as it is."])

    def _refresh_rotate(self, strict: bool):
        ws, p = self.ws, self.ws.project
        self.angle.blockSignals(True)
        if not self.angle.hasFocus():
            self.angle.setValue(0 if strict else ws.active_rotation)
        self.angle.blockSignals(False)
        self.angle.setEnabled(not strict)
        self.angle_slider.blockSignals(True)
        if not self.angle_slider.isSliderDown():
            self.angle_slider.setValue(0 if strict else round(ws.active_rotation * 10))
        self.angle_slider.blockSignals(False)
        self.angle_slider.setEnabled(not strict)
        self.reset_rot.setEnabled(not strict and ws.active_rotation != 0)
        self.rot_caption.setVisible(strict)
        self.link_note.setText(ws.link_note or "")
        self.link_note.setVisible(bool(ws.link_note))
        for left_right, b in self.flip_buttons.items():
            b.setChecked(ws.is_flipped(left_right))
        self.fill_title.setText("Fill, every gel" if p.strips else "Fill")
        self.fill.set(p.fill_mode)
        self.fill_value.setVisible(p.fill_mode == "custom")
        self.fill_value.set(p.fill_value)
        for w in (self.fill_title, self.fill, self.fill_value, self.measured, self.wedges):   # for the gels that don't keep their pixels
            w.setEnabled(ws.pixels_kept != "all")
        self.measured.setText("Pure white (255)" if p.fill_mode == "white" else f"Measured gel background ({ws.measured_background} of 255)")
        self.measured.setVisible(p.fill_mode != "custom")
        self.cards["rotate"].say(rotation_summary(ws), ws.link_note)
        self.cards["rotate"].set_help([
            "Straighten: drag along a band row or a lane edge, and the image turns to level it. A positive angle turns counter-clockwise.",
            "The angle is off while this gel keeps its original pixels, because rotating resamples it. Straighten asks before turning that off.",
            "Turn and Flip only move pixels, so they always work. A quarter turn starts this gel's crop, ticks and names over; with half a turn "
            "or a flip they go with the image.",
            "Fill paints the corners a rotation uncovers" + (", in every gel" if p.strips else "") + ". Detection always ignores them."])

    def _refresh_crop(self):
        ws, p, k = self.ws, self.ws.project, self.ws.active_strip
        r = ws.active_strip_rect
        missing = None
        self.fit_lanes.setVisible(k is None)
        if k is None:
            c = ws.crop
            self.crop_caption.setText(f"{int(c.width)} × {int(c.height)} px from ({int(c.x0)}, {int(c.y0)})")
            summary = f"{int(c.width)} × {int(c.height)} px"
        elif r is None:
            missing = ws.active_problem or "This gel isn't in the figure."
            self.crop_caption.setText(missing)
            summary = ""
        else:
            own = p.strips[k - 1].left is not None or p.strips[k - 1].right is not None
            self.crop_caption.setText(f"Columns {int(r.x0)}–{int(r.x1)}" + ("" if own else f", following {ws.gel_name(None)}'s crop")
                                      + f", rows {int(r.y0)}–{int(r.y1)} of {ws.active_size[0]} × {ws.active_size[1]} px")
            summary = f"{int(r.width)} × {int(r.height)} px"
        self.crop_buttons.setVisible(missing is None)
        self.cards["crop"].say(summary, missing)
        self.cards["crop"].set_help([
            "Edit Crop shows the whole image with the crop box over it: drag its edges or corners. Enter keeps the crop, Esc puts it back.",
            "Fit to Lanes crops around the lane dividers. Reset shows the whole image again." if k is None else
            f"Reset shows the whole scan again. A gel without left and right edges of its own follows {ws.gel_name(None)}'s crop.",
            "A crop only selects pixels, so it works with Keep original pixels on too."])
