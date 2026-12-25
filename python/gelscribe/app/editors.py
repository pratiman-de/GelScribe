"""The small editors that open when you click a label, a ladder number or a band name, and the controls they share."""
from __future__ import annotations

from typing import Callable, Optional

from PySide6.QtCore import QPoint, QRect, QSize, Qt, Signal
from PySide6.QtGui import QFontMetrics, QKeyEvent
from PySide6.QtWidgets import (QDoubleSpinBox, QFrame, QHBoxLayout, QLabel, QLayout, QLineEdit, QMenu,
                               QPlainTextEdit, QPushButton, QSizePolicy, QVBoxLayout, QWidget)

from ..core.model import format_size

EDITOR_WIDTH = 270

#: what one of each unit is worth: lengths in bases, masses in daltons
_UNITS = ({"bp": 1.0, "nt": 1.0, "kb": 1000.0, "kbp": 1000.0}, {"da": 1.0, "kd": 1000.0, "kda": 1000.0})


def parse_band_size(text: str, unit: str, sizes: list) -> Optional[float]:
    """A band size as people type it, in the ladder's unit; None for something that isn't one ("7O", 0). A unit after the number is taken
    off ("70 kDa"; "1.5 kb" is 1500 on a ladder in bp). A comma is a decimal comma, unless exactly three digits follow it and sizes, the
    ladder's own, are nearer to the number with thousands ("1,000" is 1000 on a ladder in bp, "1,500" is 1.5 on one in kb)."""
    number, factor, own = text.strip().lower(), 1.0, unit.strip().lower()
    known = [u for u in (own, *_UNITS[0], *_UNITS[1]) if u and number.endswith(u)]
    if known:
        typed = max(known, key=len)
        number = number[:-len(typed)].strip()
        kind = next((k for k in _UNITS if typed in k and own in k), None)
        if kind is not None:
            factor = kind[typed] / kind[own]

    def value(s: str) -> Optional[float]:   # digits with at most one dot, more than zero
        if not s or any(c not in "0123456789." for c in s) or s.count(".") > 1 or s == ".":
            return None
        v = float(s)
        return v if 0 < v < float("inf") else None

    def off(v: float) -> float:   # how many times too big or too small for a ladder of these sizes (1 = inside it)
        good = [x for x in sizes if x > 0]
        return max(v / max(good), min(good) / v, 1.0) if good else v
    parts = number.split(",")
    if len(parts) > 1:
        last = parts[-1].split(".")
        groups = [*parts[1:-1], last[0]]
        grouped = 1 <= len(parts[0]) <= 3 and parts[0] != "0" and all(len(g) == 3 for g in groups) and len(last) <= 2
        thousands = value(number.replace(",", "")) if grouped else None
        decimal = value(number.replace(",", ".")) if len(parts) == 2 and len(last) == 1 else None   # it may be either
        if thousands is not None and decimal is not None:
            t, d = thousands * factor, decimal * factor
            return t if off(t) <= off(d) else d
        v = thousands if thousands is not None else decimal
        return None if v is None else v * factor
    v = value(number)
    return None if v is None else v * factor


def text_width(w: QWidget, *samples: str, pad: int = 0) -> int:
    """The widest of the sample texts in this widget's font (the app's font size and scale, not a guess in pixels) plus
    padding. Sizes made from this follow Segoe UI at 150%, bigger fonts and every platform's own widths."""
    w.ensurePolished()   # the stylesheet's font size applies at polish time
    fm = QFontMetrics(w.font())
    return max((fm.horizontalAdvance(t) for t in samples), default=0) + pad


def fit_width(w: QWidget, *samples: str, floor: int = 0, chrome: int = 16) -> QWidget:
    """A field just wide enough for its widest real value: the samples, or the floor in pixels if that is more.
    `chrome` is the field's own padding and border (the stylesheet's 6 px each side plus the border)."""
    w.setFixedWidth(max(floor, text_width(w, *samples, pad=chrome)))
    return w


class _Fit:
    """Spin boxes size themselves for the widest number their range allows, so a huge range pushes the value out of
    sight (the Minimum field on Windows). These size for the widest value they really show: the sample texts and the
    current text, whatever the range."""
    samples: tuple = ()

    def _fitted(self, hint: QSize) -> QSize:
        le = self.lineEdit()
        shown = self.prefix() + le.text() + self.suffix() if le is not None else ""
        extra = hint.width() - self._natural_text_width()
        widest = text_width(self, shown, *self.samples) + 6
        return QSize(max(extra + widest, 0), hint.height())

    def _natural_text_width(self) -> int:
        self.ensurePolished()
        fm = QFontMetrics(self.font())
        w = 0
        for v in (self.minimum(), self.maximum()):
            t = self.textFromValue(v)[:18] + self.prefix() + self.suffix() + " "
            w = max(w, fm.horizontalAdvance(t))
        return w

    def sizeHint(self) -> QSize:
        return self._fitted(super().sizeHint())

    def minimumSizeHint(self) -> QSize:
        return self._fitted(super().minimumSizeHint())


def differs(field: QDoubleSpinBox, v: float) -> bool:
    """Whether the field holds something else than what it shows for v. Clicked and left as it was, it must not round v to the digits it
    has room for."""
    return abs(field.value() - float(f"{v:.{field.decimals()}f}")) > 1e-9


class FitDoubleSpinBox(_Fit, QDoubleSpinBox):
    pass


class ElidedButton(QPushButton):
    """A button whose one line of text gives way (…) instead of widening the panel or being cut off at the edge. The whole
    text is the tooltip."""

    def __init__(self, text: str = "", inset: int = 24):
        super().__init__()
        self._full, self._inset = "", inset
        self.setSizePolicy(QSizePolicy.Policy.Preferred, QSizePolicy.Policy.Fixed)   # its hint is a wish, not a minimum
        self.setText(text)

    def setText(self, text: str):
        self._full = text
        self._elide()

    def fullText(self) -> str:
        return self._full

    def _elide(self):
        avail = max(self.width() - self._inset - 4, 20) if self.width() > 40 else 10 ** 6
        shown = QFontMetrics(self.font()).elidedText(self._full, Qt.TextElideMode.ElideRight, avail)
        QPushButton.setText(self, shown)
        self.setToolTip(self._full if shown != self._full else "")

    def resizeEvent(self, e):
        super().resizeEvent(e)
        self._elide()

    def minimumSizeHint(self) -> QSize:
        return QSize(40, super().minimumSizeHint().height())


def label(text: str, kind: str = "") -> QLabel:
    l = QLabel(text)
    if kind:
        l.setProperty(kind, True)
    l.setWordWrap(kind in ("caption", "warn", "hint"))
    return l


def button(text: str, on: Optional[Callable] = None, kind: str = "", tip: str = "") -> QPushButton:
    b = QPushButton(text)
    if kind:
        b.setProperty(kind, True)
    if on:
        b.clicked.connect(on)
    if tip:
        b.setToolTip(tip)
    b.setCursor(Qt.CursorShape.PointingHandCursor)
    return b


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


class FlowLayout(QLayout):
    """Wraps its items like words in a line (recent names, ladder sizes)."""

    def __init__(self, parent=None, spacing: int = 6):
        super().__init__(parent)
        self._items = []
        self._spacing = spacing
        self.setContentsMargins(0, 0, 0, 0)

    def addItem(self, item):
        self._items.append(item)

    def count(self):
        return len(self._items)

    def itemAt(self, i):
        return self._items[i] if 0 <= i < len(self._items) else None

    def takeAt(self, i):
        return self._items.pop(i) if 0 <= i < len(self._items) else None

    def hasHeightForWidth(self):
        return True

    def heightForWidth(self, w):
        return self._place(QRect(0, 0, w, 0), dry=True)

    def setGeometry(self, rect):
        super().setGeometry(rect)
        self._place(rect, dry=False)

    def sizeHint(self):
        return self.minimumSize()

    def minimumSize(self):
        s = QSize()
        for it in self._items:
            s = s.expandedTo(it.minimumSize())
        return s

    def _place(self, rect, dry):
        x, y, line = rect.x(), rect.y(), 0
        for it in self._items:
            sz = it.sizeHint()
            if x + sz.width() > rect.right() and line > 0:
                x, y, line = rect.x(), y + line + self._spacing, 0
            if not dry:
                it.setGeometry(QRect(QPoint(x, y), sz))
            x += sz.width() + self._spacing
            line = max(line, sz.height())
        return y + line - rect.y()


class LabelField(QPlainTextEdit):
    """A label's text. Enter finishes; Ctrl+Enter (or Alt+Enter) puts a line break in the label. Grows a line at a
    time."""
    submitted = Signal()

    def __init__(self, text: str = "", placeholder: str = ""):
        super().__init__()
        self.setPlainText(text)
        self.setPlaceholderText(placeholder)
        self.setTabChangesFocus(True)
        self.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.setLineWrapMode(QPlainTextEdit.LineWrapMode.WidgetWidth)
        self.setToolTip("Enter to finish · Ctrl+Enter starts a new line")
        self.textChanged.connect(self._fit)
        self._fit()

    def _fit(self):
        lines = max(1, self.document().blockCount())
        lh = self.fontMetrics().lineSpacing()
        self.setFixedHeight(min(6, lines) * lh + 14)

    def keyPressEvent(self, e: QKeyEvent):
        if e.key() in (Qt.Key.Key_Return, Qt.Key.Key_Enter):
            if e.modifiers() & (Qt.KeyboardModifier.ControlModifier | Qt.KeyboardModifier.AltModifier
                                | Qt.KeyboardModifier.MetaModifier | Qt.KeyboardModifier.ShiftModifier):
                self.insertPlainText("\n")
            else:
                self.submitted.emit()
            return
        super().keyPressEvent(e)

    def focus_all(self):
        self.setFocus()
        self.selectAll()

    def text(self) -> str:
        return self.toPlainText()


class SizeStepper(QWidget):
    """"− 7 pt +" in one box: half-point steps, typing allowed."""
    changed = Signal(float)

    def __init__(self, value: float):
        super().__init__()
        self.value = value
        row = QHBoxLayout(self)
        row.setContentsMargins(0, 0, 0, 0)
        row.setSpacing(2)
        self.minus = button("−", lambda: self._set(self.value - 0.5))
        self.plus = button("+", lambda: self._set(self.value + 0.5))
        self.field = QLineEdit(format_size(value))
        fit_width(self.field, "100.5", floor=46)
        self.field.setAlignment(Qt.AlignmentFlag.AlignRight)
        self.field.editingFinished.connect(self._typed)
        for b in (self.minus, self.plus):
            b.setFixedWidth(28)
        row.addWidget(self.minus)
        row.addWidget(self.field)
        row.addWidget(QLabel("pt"))
        row.addWidget(self.plus)

    def _typed(self):
        if self.field.text() == format_size(self.value):   # left as it was
            return
        try:
            self._set(float(self.field.text().replace(",", ".")))
        except ValueError:
            self.field.setText(format_size(self.value))

    def _set(self, v: float):
        v = min(max(round(v * 2) / 2, 3), 48)
        self.value = v
        self.field.setText(format_size(v))
        self.changed.emit(v)

    def set_value(self, v: float):
        self.value = v
        if not self.field.hasFocus():
            self.field.setText(format_size(v))


class Popup(QFrame):
    """A small editor floating next to what was clicked. However it closes, what was typed is kept (take); only Esc drops it (drop)."""

    def __init__(self, parent: QWidget, title: str):
        super().__init__(parent, Qt.WindowType.Popup | Qt.WindowType.FramelessWindowHint)
        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
        self.setObjectName("popup")
        self.setFixedWidth(EDITOR_WIDTH + 32)
        self.box = QVBoxLayout(self)
        self.box.setContentsMargins(16, 14, 16, 14)
        self.box.setSpacing(10)
        t = QLabel(title)
        t.setStyleSheet("font-weight: 700; font-size: 14px;")
        self.box.addWidget(t)
        self.finished = False
        self.on_closed: Optional[Callable] = None              # called with this editor once it is over
        self.on_tab: Optional[Callable[[bool], bool]] = None   # Tab (True: Shift+Tab) goes to the next label; says whether it did

    def take(self, confirmed: bool) -> None:
        """What was typed goes into the figure. confirmed: with Enter, Done or a pick, not by closing the editor some other way."""

    def drop(self) -> None:
        """Esc: nothing typed is used."""

    def finish(self, keeping: bool = True, confirmed: bool = False) -> None:
        if self.finished:
            return
        self.finished = True   # first: closing comes here too
        if keeping:
            self.take(confirmed)
        else:
            self.drop()
        self.close()
        if self.on_closed is not None:
            self.on_closed(self)

    def _instead(self, fn: Callable[[], None]) -> None:
        """A button that does something else with the label: the typed text is not used."""
        self.finished = True
        fn()
        self.close()
        if self.on_closed is not None:
            self.on_closed(self)

    def closeEvent(self, e):   # a click elsewhere, or another app
        self.finish()
        super().closeEvent(e)

    def focusNextPrevChild(self, forward: bool) -> bool:
        if self.on_tab is not None and not self.finished and self.on_tab(not forward):
            return True
        return super().focusNextPrevChild(forward)

    def show_at(self, global_pos: QPoint):
        self.adjustSize()
        self._place(global_pos.x(), global_pos.y())

    def show_beside(self, anchor: QPoint, to_right: bool):
        """Level with the anchor and to its right (or left), for when what's below must stay clickable."""
        self.adjustSize()
        self._place(anchor.x() if to_right else anchor.x() - self.width(), anchor.y() - self.height() // 2)

    def _place(self, x: int, y: int):
        screen = self.screen().availableGeometry() if self.screen() else None
        if screen is not None:
            x = min(max(screen.left() + 4, x), screen.right() - self.width() - 4)
            y = min(max(screen.top() + 4, y), screen.bottom() - self.height() - 4)
        self.move(x, y)
        self.show()

    def keyPressEvent(self, e):
        if e.key() == Qt.Key.Key_Escape:
            self.finish(keeping=False)
            return
        super().keyPressEvent(e)


def size_row(stepper: SizeStepper) -> QWidget:
    w = QWidget()
    r = QHBoxLayout(w)
    r.setContentsMargins(0, 0, 0, 0)
    r.addWidget(label("Size", "caption"))
    r.addStretch(1)
    r.addWidget(stepper)
    return w


class TickEditor(Popup):
    """Band size for a ladder tick: type it or pick one of the ladder's sizes."""

    def __init__(self, parent, initial: Optional[float], guess: bool, suggestion: Optional[float], sizes: list[float],
                 unit: str, on_commit: Callable[[Optional[float]], None], on_skip: Callable[[], None],
                 on_delete: Callable[[], None], skipped: bool = False):
        super().__init__(parent, "Band size")
        self.on_commit, self.unit, self.sizes = on_commit, unit, sizes
        value = initial if initial is not None else suggestion
        row = QHBoxLayout()
        # a tick marked as no ladder band starts empty: Enter leaves it one, a size makes it a band again
        self.field = QLineEdit(format_size(value) if value is not None and not skipped else "")
        fit_width(self.field, "10000.5 kDa", floor=110)
        self.field.setToolTip("Enter to confirm · Tab for the next tick, Shift+Tab for the one before")
        self.field.returnPressed.connect(self._commit)
        self.typed = False   # something was typed, even if it says the same again: a guess typed over is the user's own
        self.field.textEdited.connect(self._edited)
        row.addWidget(self.field)
        row.addWidget(label(unit, "caption"))
        row.addStretch(1)
        self.box.addLayout(row)
        self.wrong = label("Not a size. The tick keeps the one it has.", "warn")
        self.wrong.setVisible(False)
        self.box.addWidget(self.wrong)
        if guess:
            self.box.addWidget(label("A guess from the ladder's list: confirm it or pick another.", "caption"))
        chips = QWidget()
        flow = FlowLayout(chips)
        for s in sizes:
            b = button(format_size(s), lambda _=False, s=s: self._pick(s), "chip")
            b.setCheckable(True)
            b.setChecked(value is not None and abs(s - value) < 1e-9)
            flow.addWidget(b)
        self.box.addWidget(chips)
        bottom = QHBoxLayout()
        bottom.addWidget(button("Not a ladder band", lambda: self._instead(on_skip), "link",
                                "A click that landed on something else: it keeps no size"))
        bottom.addStretch(1)
        bottom.addWidget(button("🗑", lambda: self._instead(on_delete), "danger", "Delete this tick"))
        done = button("Done", self._commit, "primary")
        done.setDefault(True)
        bottom.addWidget(done)
        self.box.addLayout(bottom)

    def showEvent(self, e):
        super().showEvent(e)
        self.field.setFocus()
        self.field.selectAll()

    def _size(self) -> Optional[float]:
        return parse_band_size(self.field.text(), self.unit, self.sizes)

    def _valid(self) -> bool:
        return not self.field.text().strip() or self._size() is not None

    def _edited(self):
        self.typed = True
        if self.wrong.isHidden() == (not self._valid()):
            self.wrong.setVisible(not self._valid())
            self.adjustSize()

    def _pick(self, s: float):
        self.field.setText(format_size(s))
        self._commit()

    def _commit(self):
        if self._valid():   # else it says what is wrong
            self.finish(confirmed=True)

    def take(self, confirmed: bool) -> None:
        if (confirmed or self.typed) and self._valid():
            self.on_commit(self._size())


class NameEditor(Popup):
    """A band name: its text, marker, size and your recent names."""

    MARKERS = [("arrow", "Arrow"), ("tick", "Tick"), ("bracket", "Bracket"), ("none", "Text")]

    def __init__(self, parent, text: str, marker: str, size: float, recent: list[str],
                 on_commit: Callable[[str, str], None], on_size: Callable[[float], None], on_delete: Callable[[], None],
                 on_forget: Callable[[str], None], new: bool = False):
        """new: the name was just added by a click, so left without text it goes again."""
        super().__init__(parent, "Band name")
        self.on_commit, self.on_delete = on_commit, on_delete
        self.marker = marker
        self.new, self.was = new, (text, marker)
        self.field = LabelField(text, "Name")
        self.field.setToolTip("Enter to finish · Tab for the next name, Shift+Tab for the one before · Ctrl+Enter starts a new line")
        self.field.submitted.connect(self._commit)
        self.box.addWidget(self.field)
        seg = QHBoxLayout()
        seg.setSpacing(2)
        self.marker_buttons = {}
        for key, title in self.MARKERS:
            b = button(title, lambda _=False, k=key: self._marker(k))
            b.setCheckable(True)
            b.setChecked(key == marker)
            self.marker_buttons[key] = b
            seg.addWidget(b)
        self.box.addLayout(seg)
        stepper = SizeStepper(size)
        stepper.changed.connect(on_size)
        self.box.addWidget(size_row(stepper))
        if recent:
            self.box.addWidget(label("Recent", "caption"))
            chips = QWidget()
            flow = FlowLayout(chips)
            for name in recent:
                b = button(name, lambda _=False, n=name: self._recent(n), "chip",
                           "Right-click to remove it from the recent names")
                b.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
                b.customContextMenuRequested.connect(lambda _p, b=b, n=name: self._forget_menu(b, n, on_forget))
                flow.addWidget(b)
            self.box.addWidget(chips)
        bottom = QHBoxLayout()
        bottom.addWidget(button("🗑  Delete", lambda: self._instead(on_delete), "danger"))
        bottom.addStretch(1)
        done = button("Done", self._commit, "primary")
        bottom.addWidget(done)
        self.box.addLayout(bottom)

    def showEvent(self, e):
        super().showEvent(e)
        self.field.focus_all()

    def _marker(self, k):
        self.marker = k
        for key, b in self.marker_buttons.items():
            b.setChecked(key == k)

    def _recent(self, name):
        self.field.setPlainText(name)
        self._commit()

    def _forget_menu(self, b, name, on_forget):
        m = QMenu(self)
        m.addAction("Remove from Recent Names", lambda: (on_forget(name), b.hide()))
        m.exec(b.mapToGlobal(QPoint(0, b.height())))

    def _commit(self):
        self.finish(confirmed=True)

    def take(self, confirmed: bool) -> None:
        if confirmed or self.new or (self.field.text(), self.marker) != self.was:
            self.on_commit(self.field.text(), self.marker)

    def drop(self) -> None:
        if self.new:
            self.on_delete()


class TextEditor(Popup):
    """A title, row title, group or lane label: its text and size."""

    def __init__(self, parent, title: str, text: str, size: float, scope: str, on_commit: Callable[[str], None],
                 on_size: Callable[[float], None], has_next: bool = False):
        """has_next: there are others of its kind, which Tab goes to."""
        super().__init__(parent, title)
        self.on_commit, self.was = on_commit, text
        self.field = LabelField(text)
        tab = "Tab for the next label, Shift+Tab for the one before · " if has_next else ""
        self.field.setToolTip(f"Enter to finish · {tab}Ctrl+Enter starts a new line")
        self.field.submitted.connect(self._commit)
        self.box.addWidget(self.field)
        stepper = SizeStepper(size)
        stepper.changed.connect(on_size)
        self.box.addWidget(size_row(stepper))
        self.box.addWidget(label(f"The size changes {scope}. Ctrl+Enter starts a new line.", "caption"))
        bottom = QHBoxLayout()
        bottom.addStretch(1)
        bottom.addWidget(button("Done", self._commit, "primary"))
        self.box.addLayout(bottom)

    def showEvent(self, e):
        super().showEvent(e)
        self.field.focus_all()

    def _commit(self):
        self.finish(confirmed=True)

    def take(self, confirmed: bool) -> None:
        if self.field.text() != self.was:
            self.on_commit(self.field.text())
