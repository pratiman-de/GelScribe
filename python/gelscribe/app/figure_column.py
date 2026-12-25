"""Several figures in one project: the column of figures at the left of the window (like a slide list) and the row along the top with
the tools over the canvas. What the commands do is in figure_actions.py."""
from __future__ import annotations

from typing import Optional

from PySide6.QtCore import QMimeData, QPoint, QRectF, QSize, Qt, QTimer
from PySide6.QtGui import QColor, QDrag, QFontMetrics, QPainter, QPainterPath, QPen
from PySide6.QtWidgets import (QApplication, QFrame, QHBoxLayout, QLabel, QLineEdit, QMenu, QScrollArea, QSizePolicy, QToolButton, QVBoxLayout,
                               QWidget)

from . import icons, theme

#: a figure's place in the column, dragged within it to move the figure: "<window>:<number>"
PLACE_MIME = "application/x-gelscribe-figure-place"


class FigurePicture(QWidget):
    """A figure's picture: always the same box whatever the figure's shape, the picture fitted in the middle. A picture made, or made
    again after an edit that changes the figure's shape, never changes its row's height, so the rows below never jump."""
    HEIGHT = 96

    def __init__(self):
        super().__init__()
        self.setFixedHeight(self.HEIGHT)
        self.image = None
        self.chosen = self.targeted = False

    def paintEvent(self, _e):
        p = QPainter(self)
        p.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.SmoothPixmapTransform)
        box = QRectF(self.rect())
        path = QPainterPath()
        path.addRoundedRect(box, 4, 4)
        p.fillPath(path, theme.qcolor("card"))
        im = self.image
        if im is not None and im.width() and im.height():
            k = min(box.width() / im.width(), box.height() / im.height())
            w, h = im.width() * k, im.height() * k
            p.save()
            p.setClipPath(path)
            p.drawImage(QRectF((box.width() - w) / 2, (box.height() - h) / 2, w, h), im)
            p.restore()
        else:   # until it is made, or when a gel's image can't be read
            s = 22
            p.drawPixmap(round((box.width() - s) / 2), round((box.height() - s) / 2), icons.icon("photo").pixmap(QSize(s, s)))
        accent = QColor(theme.ACCENT)
        if self.targeted and not self.chosen:
            accent.setAlpha(128)
        width = 2.5 if self.chosen else 1
        p.setPen(QPen(accent if self.chosen or self.targeted else theme.qcolor("line"), width))
        p.drawRoundedRect(box.adjusted(width / 2, width / 2, -width / 2, -width / 2), 4, 4)


class NameLabel(QLabel):
    """A figure's name on one line, its middle cut out when it is too long."""

    def __init__(self):
        super().__init__()
        self.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Fixed)
        self.setToolTip("Double-click to rename")

    def paintEvent(self, _e):
        p = QPainter(self)
        p.setPen(self.palette().color(self.foregroundRole()))
        p.drawText(self.rect(), Qt.AlignmentFlag.AlignCenter,
                   QFontMetrics(self.font()).elidedText(self.text().replace("\n", " "), Qt.TextElideMode.ElideMiddle, self.width()))


class NameField(QLineEdit):
    """The name being typed. Esc gives it up."""

    def __init__(self, cancel):
        super().__init__()
        self.cancel = cancel
        self.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.setProperty("figureName", True)

    def keyPressEvent(self, e):
        if e.key() == Qt.Key.Key_Escape:
            self.cancel()
            return
        super().keyPressEvent(e)


class FigureRow(QWidget):
    def __init__(self, column: "FigureColumn", uid):
        super().__init__()
        self.column, self.uid = column, uid
        self.press: Optional[QPoint] = None
        self.setAcceptDrops(True)
        row = QHBoxLayout(self)
        row.setContentsMargins(0, 0, 0, 0)
        row.setSpacing(5)
        self.number = QLabel()
        self.number.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignTop)
        self.number.setContentsMargins(0, 2, 0, 0)
        row.addWidget(self.number)
        v = QVBoxLayout()
        v.setSpacing(5)
        self.picture = FigurePicture()
        self.name = NameLabel()
        self.field = NameField(column.cancel_rename)
        self.field.editingFinished.connect(column.finish_rename)
        self.field.hide()
        v.addWidget(self.picture)
        v.addWidget(self.name)
        v.addWidget(self.field)
        row.addLayout(v, 1)

    def show_figure(self, n: int, name: str, chosen: bool, image, number_width: int) -> None:
        self.number.setText(str(n))
        self.number.setFixedWidth(number_width)
        self.name.setText(name)
        for l in (self.number, self.name):
            if l.property("chosen") != chosen or not l.property("figure"):
                l.setProperty("figure", True)
                l.setProperty("chosen", chosen)
                l.style().unpolish(l)
                l.style().polish(l)
        if self.picture.image is not image or self.picture.chosen != chosen:
            self.picture.image, self.picture.chosen = image, chosen
            self.picture.update()

    def _place(self) -> int:
        return self.column.place(self.uid)

    def mousePressEvent(self, e):
        self.press = e.position().toPoint() if e.button() == Qt.MouseButton.LeftButton else None
        if e.button() == Qt.MouseButton.LeftButton:
            self.column.setFocus()   # (a name being typed elsewhere is kept)
            e.accept()
        else:
            super().mousePressEvent(e)

    def mouseMoveEvent(self, e):
        if self.press is None or (e.position().toPoint() - self.press).manhattanLength() < QApplication.startDragDistance():
            return
        self.press = None
        drag = QDrag(self)
        md = QMimeData()
        md.setData(PLACE_MIME, f"{id(self.column)}:{self._place()}".encode())
        drag.setMimeData(md)
        drag.setPixmap(self.grab())
        drag.setHotSpot(e.position().toPoint())
        drag.exec(Qt.DropAction.MoveAction)

    def mouseReleaseEvent(self, e):
        if self.press is not None and e.button() == Qt.MouseButton.LeftButton:
            self.press = None
            self.column.choose(self._place())

    def mouseDoubleClickEvent(self, e):
        self.press = None
        if self.name.geometry().contains(e.position().toPoint()):
            self.column.rename(self._place())

    def contextMenuEvent(self, e):
        self.column.row_menu(self._place()).popup(e.globalPos())
        e.accept()

    def _dragged(self, e) -> Optional[int]:
        """The figure being dragged, from this window's own column; None for anything else."""
        if not e.mimeData().hasFormat(PLACE_MIME):
            return None
        window, _, n = bytes(e.mimeData().data(PLACE_MIME)).decode().partition(":")
        return int(n) if window == str(id(self.column)) and n.isdigit() else None

    def _target(self, on: bool):
        self.picture.targeted = on
        self.picture.update()

    def dragEnterEvent(self, e):
        if self._dragged(e) is not None:
            self._target(True)
            e.acceptProposedAction()

    def dragLeaveEvent(self, _e):
        self._target(False)

    def dropEvent(self, e):
        self._target(False)
        n = self._dragged(e)
        if n is not None:
            e.acceptProposedAction()
            dst = self._place()
            QTimer.singleShot(0, lambda: self.column.ws.move_figure(n, dst))   # once the drag is over: the rows are made anew


class FigureColumn(QFrame):
    """One row per figure: its number, small picture and name, the chosen one outlined; + and − under them. A click chooses, a drag
    moves, the up and down arrows go through them, a double-click on a name renames, and a right-click has the commands."""
    WIDTH = 160

    def __init__(self, window, ws):
        super().__init__()
        self.window_, self.ws = window, ws
        self.setObjectName("figures")
        self.setFixedWidth(self.WIDTH)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.rows: list[FigureRow] = []
        self.renaming = None
        self._shown = None
        v = QVBoxLayout(self)
        v.setContentsMargins(0, 0, 1, 0)
        v.setSpacing(0)
        self.scroll = QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll.setFrameShape(QFrame.Shape.NoFrame)
        self.scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.scroll.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        inner = QWidget()
        self.list = QVBoxLayout(inner)
        self.list.setContentsMargins(8, 10, 8, 10)
        self.list.setSpacing(12)
        self.list.addStretch(1)
        self.scroll.setWidget(inner)
        v.addWidget(self.scroll, 1)
        line = QFrame()
        line.setObjectName("rule")
        line.setFixedHeight(1)
        v.addWidget(line)
        bar = QHBoxLayout()
        bar.setContentsMargins(6, 4, 6, 4)
        bar.setSpacing(2)
        self.add_button = self._small("plus", "New Figure…", window.new_figure_dialog)
        self.delete_button = self._small("minus", "Delete Figure", lambda: ws.delete_figure())
        bar.addWidget(self.add_button)
        bar.addWidget(self.delete_button)
        bar.addStretch(1)
        v.addLayout(bar)

    def _small(self, name: str, tip: str, on) -> QToolButton:
        b = QToolButton()
        b.setIcon(icons.icon(name))
        b.setIconSize(QSize(16, 16))
        b.setToolTip(tip)
        b.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        b.clicked.connect(lambda _=False: on())
        return b

    def retheme(self):
        self.add_button.setIcon(icons.icon("plus"))
        self.delete_button.setIcon(icons.icon("minus"))
        for r in self.rows:
            r.picture.update()

    def place(self, uid) -> int:
        """The number of the figure with this id (0 when it has gone)."""
        ids = self.ws.figure_ids
        return ids.index(uid) + 1 if uid in ids else 0

    def refresh(self) -> None:
        ws = self.ws
        ids = list(ws.figure_ids)
        if [r.uid for r in self.rows] != ids:   # figures came, went or moved: the rows that stay keep their widgets
            old = {r.uid: r for r in self.rows}
            for r in self.rows:
                self.list.removeWidget(r)
            self.rows = [old.pop(uid, None) or FigureRow(self, uid) for uid in ids]
            for uid, r in old.items():
                if self.renaming == uid:
                    self.renaming = None
                r.hide()
                r.deleteLater()
            for i, r in enumerate(self.rows):
                self.list.insertWidget(i, r)
        fm = QFontMetrics(self.font())
        width = max(14, fm.horizontalAdvance(str(ws.figure_count)))
        names = ws.figures.names
        for i, r in enumerate(self.rows):
            r.show_figure(i + 1, names[i], i + 1 == ws.current_figure, ws.thumbnails.get(r.uid), width)
        self.delete_button.setEnabled(ws.figure_count > 1)
        chosen = ids[ws.current_figure - 1]
        if chosen != self._shown:
            self._shown = chosen
            self._reveal()

    def showEvent(self, e):
        super().showEvent(e)
        self._reveal()

    def _reveal(self):
        """The chosen figure's row, only as far as it takes to bring it into view, once laid out."""
        def go():
            n = self.ws.current_figure
            if self.isVisible() and 1 <= n <= len(self.rows):
                self.scroll.ensureWidgetVisible(self.rows[n - 1], 0, 10)
        QTimer.singleShot(0, self, go)

    # what a click, a key and the menus do

    def choose(self, n: int) -> None:
        self.ws.select_figure(n)

    def rename(self, n: int) -> None:
        """The name in a field, to type over."""
        if not 1 <= n <= len(self.rows):
            return
        self.ws.select_figure(n)
        r = self.rows[n - 1]
        self.renaming = r.uid
        r.field.setText(self.ws.figure_name(n))
        r.name.hide()
        r.field.show()
        r.field.setFocus()
        r.field.selectAll()

    def _end_rename(self):
        uid, self.renaming = self.renaming, None
        r = next((r for r in self.rows if r.uid == uid), None)
        if r is None:
            return None, ""
        had = r.field.hasFocus()
        r.field.hide()
        r.name.show()
        if had:
            self.setFocus()
        return uid, r.field.text()

    def finish_rename(self) -> None:
        """Enter, or a click elsewhere: the name typed is taken. The window stays on the figure it shows."""
        if self.renaming is None:
            return
        uid, text = self._end_rename()
        if self.place(uid):
            self.ws.rename_figure(self.place(uid), text)

    def cancel_rename(self) -> None:
        if self.renaming is not None:
            self._end_rename()

    def keyPressEvent(self, e):
        ws = self.ws
        if e.key() == Qt.Key.Key_Up:
            ws.select_figure(max(1, ws.current_figure - 1))
        elif e.key() == Qt.Key.Key_Down:
            ws.select_figure(min(ws.figure_count, ws.current_figure + 1))
        else:
            super().keyPressEvent(e)

    def _menu(self, items) -> QMenu:
        m = QMenu(self)
        m.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
        for it in items:
            if it is None:
                m.addSeparator()
                continue
            title, on, enabled = it
            m.addAction(title, on).setEnabled(enabled)
        return m

    def row_menu(self, n: int) -> QMenu:
        ws, w = self.ws, self.window_

        def on_it(fn):   # the figure is chosen first, so what comes goes to it
            def go():
                ws.select_figure(n)
                fn()
            return go
        return self._menu([
            ("Add Gel…", on_it(w.add_gel_dialog), True), None,
            ("New Figure…", w.new_figure_dialog, True),
            ("Duplicate Figure", lambda: ws.duplicate_figure(n), True),
            ("Rename Figure", lambda: self.rename(n), True), None,
            ("Copy Figure", on_it(w.copy_whole_figure), True),
            ("Paste Figure", w.paste_figure, ws.clipboard_has_figure()), None,
            ("Delete Figure", lambda: ws.delete_figure(n), ws.figure_count > 1)])

    def empty_menu(self) -> QMenu:
        """The empty part of the column: the chosen figure's gels, or a new figure."""
        w = self.window_
        return self._menu([("Add Gel…", w.add_gel_dialog, True), ("New Figure…", w.new_figure_dialog, True), None,
                           ("Paste Figure", w.paste_figure, self.ws.clipboard_has_figure())])

    def contextMenuEvent(self, e):
        self.empty_menu().popup(e.globalPos())


class TopBar(QFrame):
    """The row along the top: the figures column's button at the far left, the tools centred over the canvas (not the window), and at the
    right the figure's place in the project and what the window adds (see `right`)."""

    def __init__(self):
        super().__init__()
        self.setObjectName("topbar")
        self.setFixedHeight(42)
        self.left = QWidget(self)
        self.tools = QWidget(self)
        self.right = QWidget(self)
        self.left_edge = self.right_edge = 0   # how much of the width the column and the inspector take
        for w in (self.left, self.tools, self.right):
            h = QHBoxLayout(w)
            h.setContentsMargins(0, 0, 0, 0)
            h.setSpacing(4)

    def set_edges(self, left: int, right: int) -> None:
        if (left, right) != (self.left_edge, self.right_edge):
            self.left_edge, self.right_edge = left, right
        self.arrange()

    def arrange(self) -> None:
        h = self.height() - 1
        size = {}
        for w in (self.left, self.tools, self.right):
            w.layout().activate()
            size[w] = w.sizeHint()
            w.resize(size[w])
        y = lambda w: (h - size[w].height()) // 2   # noqa: E731
        margin = 8
        self.left.move(margin, y(self.left))
        self.right.move(self.width() - margin - size[self.right].width(), y(self.right))
        centre = (self.left_edge + self.width() - self.right_edge) / 2
        x = centre - size[self.tools].width() / 2
        x = min(x, self.right.x() - margin - size[self.tools].width())   # never over what is at either end
        self.tools.move(round(max(x, margin * 2 + size[self.left].width())), y(self.tools))

    def resizeEvent(self, e):
        super().resizeEvent(e)
        self.arrange()
