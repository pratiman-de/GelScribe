"""The document window: the row of tools along the top, the column of figures, the canvas (or the drop zone while there's no image),
the inspector and the menus."""
from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path
from typing import Optional

from PySide6.QtCore import QByteArray, QEvent, QMimeData, QPoint, QSize, Qt, QTimer, QUrl
from PySide6.QtGui import QAction, QActionGroup, QDesktopServices, QFontMetrics, QIcon, QKeySequence, QPainter
from PySide6.QtWidgets import (QAbstractSpinBox, QApplication, QDialog, QFileDialog, QFrame, QHBoxLayout, QLabel, QLineEdit, QMainWindow, QMenu,
                               QPlainTextEdit, QPushButton, QSizePolicy, QStackedWidget, QToolButton, QVBoxLayout, QWidget)

from .. import __version__
from ..core import labels as ql
from ..core.licor_zip import is_zip_file
from ..core.model import Role
from ..core.package import EXTENSION, INDEX_FILE, PROJECT_FILE, ProjectError, is_project_path
from ..core.scheme import MIME
from . import dialogs, icons, keys, new_scans, theme
from .canvas import Canvas
from .editors import button, label, text_width
from .export_all import export_all
from .figure_actions import write_replacing
from .figure_column import FigureColumn, TopBar
from .inspector import Inspector, hrow
from .label_editors import LabelEditors
from .overlay_dialog import AddOverlayDialog
from .workspace import TOOL_HINT, TOOL_TITLE, TOOLS, Workspace

RESOURCES = Path(__file__).parent / "resources"
IMAGE_FILTER = "Images (*.png *.tif *.tiff *.jpg *.jpeg)"
OPEN_FILTER = "Images and LI-COR zips (*.png *.tif *.tiff *.jpg *.jpeg *.zip)"   # what opens a new project (not Add Gel)


def file_stem(text: str) -> str:
    """A title as the start of a file name: line breaks become spaces, and characters a Mac or PC file name can't hold
    become dashes."""
    t = re.sub(r"\s*\n\s*", " ", text)
    return re.sub(r'[\\/:*?"<>|\x00-\x1f]', "-", t).strip(" .") or "figure"


def app_icon() -> QIcon:
    base = Path(getattr(sys, "_MEIPASS", ""), "gelscribe", "app", "resources") if hasattr(sys, "_MEIPASS") else RESOURCES
    p = base / ("icon.ico" if sys.platform == "win32" else "icon.png")   # the .ico has each size Windows asks for
    return QIcon(str(p if p.exists() else RESOURCES / "icon.png"))


def show_in_folder(files: list) -> None:
    """Opens the folder of the files in Explorer or the Finder with the first one selected; elsewhere just the folder."""
    first = Path(files[0])
    if sys.platform == "win32":
        subprocess.Popen(f'explorer /select,"{first}"')   # (its own quoting, not Python's)
    elif sys.platform == "darwin":
        subprocess.Popen(["open", "-R", *map(str, files)])
    else:
        QDesktopServices.openUrl(QUrl.fromLocalFile(str(first.parent)))


class OneLine(QLabel):
    """A line of the status bar: what doesn't fit ends in "…" and is in the tooltip."""

    def __init__(self):
        super().__init__()
        self.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)

    def _cut(self) -> str:
        return QFontMetrics(self.font()).elidedText("  ".join(self.text().split("\n")), Qt.TextElideMode.ElideRight, self.contentsRect().width())

    def paintEvent(self, _e):
        p = QPainter(self)
        p.setPen(self.palette().color(self.foregroundRole()))
        cut = self._cut()
        p.drawText(self.contentsRect(), Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft, cut)
        self.setToolTip(self.text() if cut.endswith("…") and cut != self.text() else "")


class DropZone(QWidget):
    """The empty window: drop a gel or blot image, or choose one. More than one stacks them in one figure."""

    def __init__(self, on_images, on_example=None):
        """on_example: "Try an Example", when there is one."""
        super().__init__()
        self.on_images = on_images
        self.setAcceptDrops(True)
        outer = QVBoxLayout(self)
        outer.addStretch(1)
        card = QFrame()
        card.setObjectName("dropcard")
        card.setFixedWidth(500)
        v = QVBoxLayout(card)
        v.setContentsMargins(40, 40, 40, 40)
        v.setSpacing(12)
        logo = QLabel()
        logo.setPixmap(app_icon().pixmap(QSize(112, 112)))
        logo.setAlignment(Qt.AlignmentFlag.AlignCenter)
        v.addWidget(logo)
        t = QLabel("Drop a gel/blot image")
        t.setStyleSheet("font-size: 20px; font-weight: 700;")
        t.setAlignment(Qt.AlignmentFlag.AlignCenter)
        v.addWidget(t)
        s = label("PNG, TIFF or JPEG. Source files are never modified.\nDrop more than one to stack them in one figure.",
                  "caption")
        s.setAlignment(Qt.AlignmentFlag.AlignCenter)
        s.setStyleSheet("font-size: 13px;")
        v.addWidget(s)
        b = button("Choose Image…", self._choose, "primary")
        b.setStyleSheet("padding: 8px 18px; font-size: 14px;")
        row = QHBoxLayout()
        row.addStretch(1)
        row.addWidget(b)
        row.addStretch(1)
        v.addLayout(row)
        if on_example is not None:
            self.example = button("Try an Example", on_example, "link", "Opens a finished figure made from an invented blot, to look around in and change")
            self.example.setStyleSheet(f"color: {theme.ACCENT};")
            v.addWidget(hrow("stretch", self.example, "stretch"))
        self.card = card
        h = QHBoxLayout()
        h.addStretch(1)
        h.addWidget(card)
        h.addStretch(1)
        outer.addLayout(h)
        outer.addStretch(1)

    def _choose(self):
        paths, _ = QFileDialog.getOpenFileNames(self, "Choose a gel or blot image (several stack into one figure)", "",
                                                OPEN_FILTER)
        if paths:
            self.on_images([Path(x) for x in paths])

    def _target(self, on: bool):
        self.card.setProperty("targeted", on)
        self.card.style().unpolish(self.card)
        self.card.style().polish(self.card)

    def dragEnterEvent(self, e):
        if e.mimeData().hasUrls():
            e.acceptProposedAction()
            self._target(True)

    def dragLeaveEvent(self, e):
        self._target(False)

    def dropEvent(self, e):
        self.dragLeaveEvent(e)
        urls = [Path(u.toLocalFile()) for u in e.mimeData().urls() if u.isLocalFile()]
        if urls:
            self.on_images(urls)


class GelSwitcher(QWidget):
    """One pill above the canvas when there are several gels: Figure, then each gel from the top (the one with the lanes is
    tagged). The chosen one is filled with the accent color: Figure while the whole figure shows, else the gel on view.
    A gel here is the chosen gel too, and the Gels list follows it."""

    def __init__(self, ws: Workspace):
        super().__init__()
        self.ws = ws
        row = QHBoxLayout(self)
        row.setContentsMargins(0, 8, 0, 4)
        row.addStretch(1)
        self.pill = QFrame()
        self.pill.setObjectName("pill")
        self.inner = QHBoxLayout(self.pill)
        self.inner.setContentsMargins(3, 3, 3, 3)
        self.inner.setSpacing(2)
        row.addWidget(self.pill)
        row.addStretch(1)
        self.buttons: list[tuple[QPushButton, Optional[int]]] = []   # Figure first (None), then each gel's number
        self._sig = None
        self.setVisible(False)

    def refresh(self):
        ws, p = self.ws, self.ws.project
        several = bool(p.strips) and ws.has_image
        self.setVisible(several)
        if not several:
            self._sig = None
            return
        order = p.stack_order
        sig = tuple(order)
        if sig != self._sig:   # rebuilt when gels come, go or change places
            self._sig = sig
            while self.inner.count():
                it = self.inner.takeAt(0)
                if it.widget() is not None:
                    it.widget().deleteLater()
            self.buttons = []
            figure = QPushButton("Figure")
            figure.setCheckable(True)
            figure.clicked.connect(lambda _=False: ws.show_figure())
            self.inner.addWidget(figure)
            self.buttons.append((figure, -1))
            for n, k in enumerate(order):
                b = QPushButton(f"Gel {n + 1}" + ("  LANES" if k is None else ""))
                b.setCheckable(True)
                b.setToolTip(f"Gel {n + 1} on its own" + (": the gel with the lanes, as a figure of its own" if k is None else ""))
                b.clicked.connect(lambda _=False, k=k: ws.show_gel(k))
                self.inner.addWidget(b)
                self.buttons.append((b, k))
        shown = ws.shows_gel
        for b, k in self.buttons:
            b.setChecked(not shown if k == -1 else (shown and k == ws.active_strip))


class MainWindow(QMainWindow):
    def __init__(self, controller, ws: Workspace):
        super().__init__()
        self.ctl = controller
        self.ws = ws
        self.setWindowIcon(app_icon())
        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)   # frees the image and caches when it closes
        self.setAcceptDrops(True)
        self.resize(1440, 920)
        self.setMinimumSize(980, 640)
        central = QWidget()
        whole = QVBoxLayout(central)
        whole.setContentsMargins(0, 0, 0, 0)
        whole.setSpacing(0)
        self.top_bar = self._top_bar()
        whole.addWidget(self.top_bar)
        h = QHBoxLayout()
        h.setContentsMargins(0, 0, 0, 0)
        h.setSpacing(0)
        whole.addLayout(h, 1)
        self.figures = FigureColumn(self, ws)
        h.addWidget(self.figures)
        self.stack = QStackedWidget()
        self.drop = DropZone(self.adopt_images, self._example)
        self.canvas = Canvas(ws)
        self.editors = LabelEditors(self, self.canvas, ws)
        ws.end_editing = self.end_editing
        ws.give_up_drag = self.canvas.cancel_drag
        self.stack.addWidget(self.drop)
        self.stack.addWidget(self.canvas)
        self.switcher = GelSwitcher(ws)   # just above the canvas, with several gels
        centre = QWidget()
        cv = QVBoxLayout(centre)
        cv.setContentsMargins(0, 0, 0, 0)
        cv.setSpacing(0)
        cv.addWidget(self.switcher)
        cv.addWidget(self.stack, 1)
        h.addWidget(centre, 1)
        self.inspector = Inspector(ws)
        h.addWidget(self.inspector)
        self.setCentralWidget(central)
        self._status()
        self._menus()
        self.canvas.tick_editor.connect(self.show_tick_editor)
        self.canvas.name_editor.connect(self.show_name_editor)
        self.canvas.text_editor.connect(self.show_text_editor)
        self.canvas.lane_editor.connect(self.editors.lane_label)
        self.canvas.group_editor.connect(self.editors.group)
        self.canvas.zoom_changed.connect(lambda z: self.zoom_label.setText(f"{z}%"))
        ws.changed.connect(self.refresh)
        ws.view_changed.connect(self.refresh)
        ws.undo.cleanChanged.connect(self.refresh)
        ws.message.connect(self.show_message)
        ws.ask_straighten.connect(self.ask_straighten)
        ws.ask_contrast_export.connect(self.ask_contrast_export)
        ws.ask_export_dpi.connect(self.ask_export_dpi)
        ws.problem_raised.connect(self.show_problem)
        ws.said.connect(self.say)
        ws.figures_changed.connect(self.refresh_figures)
        ws.second_channel_offered.connect(self.ask_second_channel)
        self.refresh()

    # ------------------------------------------------------------------------------------------------ chrome

    def _top_bar(self) -> TopBar:
        bar = TopBar()
        self.figures_button = self._tool_button("figures", "Show or hide the figures", lambda: self.ws.show_figures(not self.ws.shows_figures),
                                                checkable=True)
        bar.left.layout().addWidget(self.figures_button)
        row = bar.tools.layout()
        self.tool_buttons = {}
        for tid, title, key, _hint in TOOLS:
            b = QToolButton()
            b.setIcon(icons.tool_icon(tid))
            b.setIconSize(QSize(20, 20))
            b.setCheckable(True)
            b.setFocusPolicy(Qt.FocusPolicy.NoFocus)
            b.setToolTip(f"{title} ({key})")
            b.clicked.connect(lambda _=False, t=tid: self.ws.set_tool(t))
            self.tool_buttons[tid] = b
            row.addWidget(b)
        line = QFrame()
        line.setFixedSize(1, 22)
        line.setObjectName("sep")
        row.addSpacing(4)
        row.addWidget(line)
        row.addSpacing(4)
        self.text_button = self._tool_button("text", "Text sizes", self._text_sizes_menu)
        self.snap_button = self._tool_button("snap", "Snap to band centers (hold Alt to place freely)",
                                             lambda: self._toggle("snapping"), checkable=True)
        self.contrast_button = self._tool_button("contrast", "Brightness & Contrast (Ctrl+Shift+B)",
                                                 self.ws.show_brightness_contrast)
        self.guides_button = self._tool_button("eye", "Show or hide guides (Ctrl+')", lambda: self._toggle("show_guides"))
        for b in (self.text_button, self.snap_button, self.contrast_button, self.guides_button):
            row.addWidget(b)
        right = bar.right.layout()
        self.place_label = QLabel()   # "Figure 2 of 3"
        self.place_label.setObjectName("place")
        self.place_label.setFixedHeight(22)
        right.addWidget(self.place_label)
        self.badge = QPushButton()
        self.badge.setObjectName("badge")
        self.badge.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.badge.clicked.connect(lambda: self.ws.show_original_pixels())
        right.addWidget(self.badge)
        self.copy_button = self._tool_button("copy", "Copy Figure", self.copy_figure)
        self.export_button = self._tool_button("export", "Export", lambda: None)
        self.export_button.setPopupMode(QToolButton.ToolButtonPopupMode.InstantPopup)   # its menu is made in _menus
        self.inspector_button = self._tool_button("inspector", "Show or hide the inspector", lambda: self._toggle("inspector_visible"),
                                                  checkable=True)
        for b in (self.copy_button, self.export_button, self.inspector_button):
            right.addWidget(b)
        return bar

    def _tool_button(self, name, tip, on, checkable=False) -> QToolButton:
        b = QToolButton()
        b.setIcon(icons.icon(name))
        b.setIconSize(QSize(20, 20))
        b.setToolTip(tip)
        b.setCheckable(checkable)
        b.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        b.clicked.connect(lambda _=False: on())
        return b

    def _toggle(self, attr):
        setattr(self.ws, attr, not getattr(self.ws, attr))
        self.ws.view_changed.emit()

    def _text_sizes_menu(self):
        self.ws.set_tab("labels")
        self.ws.inspector_visible = True
        self.ws.view_changed.emit()
        self.inspector.show_text_sizes()

    def _status(self):
        sb = self.statusBar()
        self.tool_label = QLabel()
        self.tool_label.setObjectName("toolname")
        self.hint_label = OneLine()
        self.note_icon = QLabel()   # the check mark of something done, the triangle of a warning
        self.note_icon.setContentsMargins(8, 0, 0, 0)
        self.show_files_button = button("Show in Folder", self._show_files, "link")
        sb.addWidget(self.note_icon)
        sb.addWidget(self.tool_label)
        sb.addWidget(self.hint_label, 1)
        sb.addWidget(self.show_files_button)
        self._note = None   # what a command had to say: ("done" or "warn", text, the files it saved)
        self._note_timer = QTimer(self)
        self._note_timer.setSingleShot(True)
        self._note_timer.timeout.connect(self._note_over)
        self.problem_label = QLabel()   # a gel whose image can't be read, said wherever you're working
        self.problem_label.setProperty("warn", True)
        sb.addPermanentWidget(self.problem_label)
        self.lanes_label = QLabel()
        sb.addPermanentWidget(self.lanes_label)
        self.zoom_out_button = self._zoom_button("−", "out")
        sb.addPermanentWidget(self.zoom_out_button)
        self.zoom_label = QPushButton("100%")
        self.zoom_label.setProperty("link", True)
        self.zoom_label.setMinimumWidth(text_width(self.zoom_label, "6400%", pad=8))   # the widest zoom, whatever the font
        self.zoom_label.setToolTip("Zoom to fit (Ctrl+0)")
        self.zoom_label.clicked.connect(lambda: self.ws.zoom_request.emit("fit"))
        sb.addPermanentWidget(self.zoom_label)
        self.zoom_in_button = self._zoom_button("+", "in")
        sb.addPermanentWidget(self.zoom_in_button)

    def _zoom_button(self, text, z):
        b = QPushButton(text)
        b.setProperty("link", True)
        b.setFixedWidth(22)
        b.clicked.connect(lambda: self.ws.zoom_request.emit(z))
        return b

    def _menus(self):
        mb = self.menuBar()
        ctl, ws = self.ctl, self.ws
        self.key_actions: dict[str, QAction] = {}   # the ones Settings › Shortcuts can change, by id

        def act(menu, text, fn, shortcut=None, checkable=False, key=None):
            a = QAction(text, self)
            if shortcut:
                a.setShortcut(QKeySequence(shortcut))
            if key:
                self.key_actions[key] = a   # its keys come from apply_keys
            a.setCheckable(checkable)
            a.triggered.connect(fn)
            menu.addAction(a)
            return a

        f = mb.addMenu("&File")
        act(f, "&New", ctl.new_window, QKeySequence.StandardKey.New)
        self.a_new_labels = act(f, "New Gel with These Labels…", self.new_gel_with_labels, key="newGelWithLabels")
        self.a_add_gel = act(f, "Add Gel…", self.add_gel_dialog)   # more gels, or a cut membrane's other pieces, below
        # two gray scans of one membrane as one color gel
        self.a_add_overlay = act(f, "Add Overlay…", self.add_overlay_dialog)
        f.addSeparator()
        # more figures in this project, each with its own gels and labels
        self.a_new_figure = act(f, "New Figure…", self.new_figure_dialog)
        self.a_duplicate_figure = act(f, "Duplicate Figure", lambda: ws.duplicate_figure())
        self.a_delete_figure = act(f, "Delete Figure", lambda: ws.delete_figure())
        f.addSeparator()
        act(f, "&Open…", ctl.open_dialog, QKeySequence.StandardKey.Open)
        act(f, "Open Project Folder…", ctl.open_folder_dialog)
        act(f, "Open Example", ctl.open_example)   # a copy of its own, in an empty window or a new one
        self.recent_menu = f.addMenu("Open Recent")
        f.aboutToShow.connect(self._fill_recent)   # not on every change: it looks at the disk
        self.recent_menu.aboutToShow.connect(self._fill_recent)
        self._fill_recent()
        f.addSeparator()
        act(f, "&Close", self.close, QKeySequence.StandardKey.Close)
        self.a_save = act(f, "&Save", self.save, QKeySequence.StandardKey.Save)
        act(f, "Save &As…", self.save_as, "Ctrl+Shift+S")
        self.a_export_all = act(f, "Export All Figures…", lambda: export_all(self))
        f.addSeparator()
        act(f, "E&xit", ctl.quit, "Ctrl+Q")

        e = mb.addMenu("&Edit")
        # (not the stack's own actions: those would miss what is still being typed or dragged, see workspace._Steps)
        self.a_undo = act(e, "&Undo", lambda: ws.undo.undo(), QKeySequence.StandardKey.Undo)
        self.a_redo = act(e, "&Redo", lambda: ws.undo.redo())
        self.a_redo.setShortcuts([QKeySequence.StandardKey.Redo, QKeySequence("Ctrl+Y")])
        for sig in (ws.undo.canUndoChanged, ws.undo.canRedoChanged, ws.undo.undoTextChanged, ws.undo.redoTextChanged, ws.changed):
            sig.connect(self._undo_state)
        self._undo_state()
        e.addSeparator()
        # a text field takes these keys itself, so what is selected in it is what is copied
        self.a_copy = act(e, "&Copy", self.edit_copy, QKeySequence.StandardKey.Copy)
        self.a_paste = act(e, "&Paste", self.edit_paste, QKeySequence.StandardKey.Paste)
        e.addSeparator()
        self.a_copy_labels = act(e, "Copy Labels", self.copy_labels, key="copyLabels")
        self.a_paste_labels = act(e, "Paste Labels", lambda: self.paste_labels(False), key="pasteLabels")
        self.a_paste_pos = act(e, "Paste Labels and Positions", lambda: self.paste_labels(True),
                               key="pasteLabelsAndPositions")
        self.a_copy_lanes = act(e, "Copy Lane Labels", self.copy_lane_labels)
        self.a_paste_lanes = act(e, "Paste Lane Labels", self.paste_lane_labels)
        e.addSeparator()
        act(e, "Settings…", ctl.show_settings, "Ctrl+,").setMenuRole(QAction.MenuRole.PreferencesRole)

        v = mb.addMenu("&View")
        act(v, "Zoom to Fit", lambda: ws.zoom_request.emit("fit"), key="zoomFit")
        act(v, "Actual Pixels", lambda: ws.zoom_request.emit("actual"), key="zoomActual")
        act(v, "Zoom In", lambda: ws.zoom_request.emit("in"), key="zoomIn")
        act(v, "Zoom Out", lambda: ws.zoom_request.emit("out"), key="zoomOut")
        v.addSeparator()
        self.a_guides = act(v, "Show Guides", lambda: self._toggle("show_guides"), checkable=True, key="toggleGuides")
        self.a_inspector = act(v, "Show Inspector", lambda: self._toggle("inspector_visible"), checkable=True,
                               key="toggleInspector")
        self.a_figures = act(v, "Show Figures", lambda: ws.show_figures(not ws.shows_figures), checkable=True, key="toggleFigures")
        v.addSeparator()
        looks = v.addMenu("Appearance")
        group = QActionGroup(self)
        self.appearance_actions = {}
        for key, title in (("dark", "Dark"), ("light", "Light")):
            a = QAction(title, self, checkable=True)
            a.setChecked(theme.mode == key)
            a.triggered.connect(lambda _=False, k=key: ctl.set_appearance(k))
            group.addAction(a)
            looks.addAction(a)
            self.appearance_actions[key] = a

        x = mb.addMenu("E&xport")
        self.export_actions = [act(x, "PDF…", lambda: self.export("pdf"), key="exportPDF"),
                               act(x, "TIFF…", lambda: self.export("tiff"), key="exportTIFF"),
                               act(x, "PNG…", lambda: self.export("png"), key="exportPNG"),
                               act(x, "SVG…", lambda: self.export("svg"), key="exportSVG")]
        x.addSeparator()
        self.export_actions.append(act(x, "Copy Figure", self.copy_figure, key="copyFigure"))
        x.addAction(self.a_export_all)
        self.export_button.setMenu(QMenu(self))
        self.export_button.menu().addActions(self.export_actions[:4])
        x.addSeparator()
        self.res_menu = x.addMenu("PNG and TIFF Resolution")
        self.res_menu.aboutToShow.connect(self._fill_resolutions)

        fm = mb.addMenu("F&ormat")
        act(fm, "Bigger Text", lambda: ws.bump_text(0.5), key="biggerText")
        act(fm, "Smaller Text", lambda: ws.bump_text(-0.5), key="smallerText")
        fm.addSeparator()
        self.flip_actions = {lr: act(fm, title, lambda _=False, lr=lr: ws.flip_active(lr), checkable=True)
                             for lr, title in ((True, "Flip Horizontally"), (False, "Flip Vertically"))}
        fm.aboutToShow.connect(self._fill_flips)

        t = mb.addMenu("&Tools")
        for tid, title, _key, _hint in TOOLS:   # window shortcuts: a tool's key works anywhere but a text field
            act(t, title, lambda _=False, tid=tid: ws.set_tool(tid), key="tool:" + tid)
        t.addSeparator()
        self.a_snap = act(t, "Snap to Band Centers", lambda: self._toggle("snapping"), None, True)
        act(t, "Brightness && Contrast…", ws.show_brightness_contrast, key="brightnessContrast")

        hm = mb.addMenu("&Help")
        act(hm, "Check for Updates…", ctl.check_for_updates)
        hm.addSeparator()
        act(hm, "About GelScribe", self.about)
        keys.store().changed.connect(self.apply_keys)
        self.apply_keys()

    def _fill_flips(self):
        """Format > Flip: ticked for the way the chosen gel is mirrored; off until there is a picture."""
        for lr, a in self.flip_actions.items():
            a.setChecked(self.ws.is_flipped(lr))
            a.setEnabled(self.ws.working is not None)

    def apply_keys(self):
        """The shortcuts from Settings › Shortcuts: on the menu commands and tools, and in the tips along the top."""
        s = keys.store()
        for sid, a in self.key_actions.items():
            a.setShortcut(s.sequence(sid))

        def tip(text, sid):
            k = s.shown(sid)
            return f"{text} ({k})" if k else text
        for tid, b in self.tool_buttons.items():
            b.setToolTip(tip(TOOL_TITLE[tid], "tool:" + tid))
        self.contrast_button.setToolTip(tip("Brightness & Contrast", "brightnessContrast"))
        self.guides_button.setToolTip(tip("Show or hide guides", "toggleGuides"))
        self.figures_button.setToolTip(tip("Show or hide the figures", "toggleFigures"))
        self.inspector_button.setToolTip(tip("Show or hide the inspector", "toggleInspector"))
        self.copy_button.setToolTip(tip(self.ws.copy_title, "copyFigure") + "\nA picture for other apps, and the figure itself for another "
                                    "GelScribe project")

    def retheme(self):
        """After View › Appearance: what the window paints itself (icons, canvas, histogram) follows the new look."""
        for tid, b in self.tool_buttons.items():
            b.setIcon(icons.tool_icon(tid))
        for name, b in (("text", self.text_button), ("snap", self.snap_button), ("contrast", self.contrast_button),
                        ("figures", self.figures_button), ("copy", self.copy_button), ("export", self.export_button),
                        ("inspector", self.inspector_button)):
            b.setIcon(icons.icon(name))
        self._eye = None
        self.figures.retheme()
        self.inspector.retheme()
        for key, a in self.appearance_actions.items():
            a.setChecked(theme.mode == key)
        self.inspector.refresh()
        self.refresh()
        self.inspector.panels["figure"].hist.update()
        self.canvas.update()

    def _fill_resolutions(self):
        m = self.res_menu
        m.clear()
        ws = self.ws
        if ws.layout is None:
            return
        g = QActionGroup(m)
        current = ws.resampled_export_dpi
        native = QAction(f"Native, {ws.native_dpi} dpi (gel pixels 1:1)", m, checkable=True)
        native.setChecked(current is None)
        native.triggered.connect(lambda: ws.request_export_dpi(None))
        g.addAction(native)
        m.addAction(native)
        options = [d for d in (300.0, 600.0, 1200.0) if abs(d - ws.native_dpi) > 0.5]
        if current is not None and current not in options:
            options = sorted(options + [current])
        for d in options:
            a = QAction(f"{int(d)} dpi (gel resampled)", m, checkable=True)
            a.setChecked(current == d)
            a.triggered.connect(lambda _=False, d=d: ws.request_export_dpi(d))
            g.addAction(a)
            m.addAction(a)

    # what the status line says: a warning first, then what a command just did, else the tool

    def show_message(self, m: str):
        self._say("warn", m, 8)

    def say(self, text: str, seconds: float, files: list):
        """Workspace.say: what came of a command, and the files it made."""
        self._say("done", text, seconds, files)

    def _say(self, kind: str, text: str, seconds: float, files: list = ()):
        self._note = (kind, text, [str(f) for f in files])
        self._note_timer.start(round(seconds * 1000))
        self._refresh_status()

    def _note_over(self):
        self._note = None
        self._refresh_status()

    def _show_files(self):
        if self._note and self._note[2]:
            show_in_folder(self._note[2])

    def _refresh_status(self):
        ws, has = self.ws, self.ws.has_image
        title, hint, kind, files = "", "", "", []
        if has and ws.placing_unit:
            title, hint = f"Place {ws.project.ladder.unit if ws.project.ladder else 'kDa'}", "Click at the height where it should sit · Esc cancels"
        elif has and ws.tool_note:
            hint, kind = ws.tool_note, "warn"
        elif self._note:
            kind, hint, files = self._note
        elif has:
            title, hint = TOOL_TITLE[ws.tool], TOOL_HINT[ws.tool]
        self.tool_label.setText(title)
        self.tool_label.setVisible(bool(title))
        self.hint_label.setText(hint)
        if self.hint_label.property("note") != kind:
            self.hint_label.setProperty("note", kind)
            self.hint_label.style().unpolish(self.hint_label)
            self.hint_label.style().polish(self.hint_label)
        self.note_icon.setVisible(bool(kind))
        if kind:
            self.note_icon.setPixmap(icons.icon("check" if kind == "done" else "warn").pixmap(QSize(15, 15)))
        self.show_files_button.setVisible(bool(files))

    def _undo_state(self, *_):
        u = self.ws.undo
        self.a_undo.setEnabled(u.canUndo())
        self.a_undo.setText(f"&Undo {u.undoText()}".strip())
        self.a_redo.setEnabled(u.canRedo())
        self.a_redo.setText(f"&Redo {u.redoText()}".strip())

    #: the badge: its words, what they mean
    BADGE = {"all": ("Original pixels", "Exports carry the original pixels, untouched"),
             "some": ("Mixed", "Some gels keep their original pixels; the others' adjustments go into exports (each gel has its own switch)"),
             "none": ("Adjusted pixels", "Keep original pixels is off: exports include your adjustments")}

    def refresh_figures(self, *_):
        """The column of figures, and "Figure 2 of 3"."""
        ws = self.ws
        place = ws.figure_place_text
        self.place_label.setText(place or "")
        self.place_label.setVisible(bool(place))
        if place:
            self.place_label.setToolTip(ws.figure_name(ws.current_figure))
        shows = ws.has_image and ws.shows_figures
        self.figures.setVisible(shows)
        if shows:
            self.figures.refresh()
        self.a_delete_figure.setEnabled(ws.has_image and ws.figure_count > 1)
        self.figures_button.setChecked(ws.shows_figures)
        self.a_figures.setChecked(ws.shows_figures)
        self.top_bar.set_edges(FigureColumn.WIDTH if shows else 0, self.inspector.width() if ws.inspector_visible else 0)

    def refresh(self, *_):
        ws = self.ws
        has = ws.has_image
        self.stack.setCurrentWidget(self.canvas if has else self.drop)
        self.switcher.refresh()
        self.setWindowTitle(f"{ws.title}[*] - GelScribe")
        self.setWindowModified(ws.dirty)
        for tid, b in self.tool_buttons.items():
            b.setChecked(ws.tool == tid)
        lanes = self.tool_buttons["lanes"]   # on a gel's view whose dividers are another gel's
        if lanes.isEnabled() == ws.lanes_tool_off:
            lanes.setEnabled(not ws.lanes_tool_off)
            if ws.lanes_tool_off:
                lanes.setToolTip(ws.lanes_tool_note)
            else:
                self.apply_keys()   # the tip with its shortcut again
        self.snap_button.setChecked(ws.snapping)
        eye = "eye" if ws.show_guides else "eye_off"
        if eye != getattr(self, "_eye", None):
            self._eye = eye
            self.guides_button.setIcon(icons.icon(eye))
        self.a_guides.setChecked(ws.show_guides)
        self.a_inspector.setChecked(ws.inspector_visible)
        self.inspector_button.setChecked(ws.inspector_visible)
        self.a_snap.setChecked(ws.snapping)
        self.inspector.setVisible(ws.inspector_visible and has)
        self.top_bar.setVisible(has)
        for a in self.export_actions + [self.a_copy_labels, self.a_paste_labels, self.a_paste_pos, self.a_copy_lanes, self.a_paste_lanes,
                                        self.a_new_labels, self.a_add_gel, self.a_new_figure, self.a_duplicate_figure, self.a_export_all,
                                        self.a_figures, self.a_copy]:
            a.setEnabled(has)
        self.a_add_overlay.setEnabled(has and ws.can_add_overlay)
        for a, fmt in zip(self.export_actions, ("PDF", "TIFF", "PNG", "SVG")):   # they name the gel on view
            a.setText(ws.export_title(fmt))
        if self.export_actions[4].text() != ws.copy_title:
            self.export_actions[4].setText(ws.copy_title)
            self.apply_keys()
        kept = ws.pixels_kept
        self.badge.setText(self.BADGE[kept][0])
        self.badge.setToolTip(self.BADGE[kept][1])
        if self.badge.property("kept") != kept:
            self.badge.setProperty("kept", kept)
            self.badge.style().unpolish(self.badge)
            self.badge.style().polish(self.badge)
        self._refresh_status()
        n = ws.project.lane_count
        self.lanes_label.setText(f"{n} lane{'' if n == 1 else 's'}   " if has else "")
        self.zoom_label.setText(f"{self.canvas.zoom_percent()}%")
        for b in (self.zoom_out_button, self.zoom_label, self.zoom_in_button):   # nothing to zoom without an image
            b.setVisible(has)
        problem = ws.unreadable_gel if has else None
        self.problem_label.setText(problem or "")
        self.problem_label.setVisible(bool(problem))
        self.refresh_figures()

    def _fill_recent(self):
        recent = self.ctl.recent()
        self.recent_menu.clear()
        for p in recent:
            self.recent_menu.addAction(Path(p).name, lambda p=p: self.ctl.open_path(Path(p)))
        self.recent_menu.setEnabled(bool(recent))

    # ------------------------------------------------------------------------------------------------ editors

    def end_editing(self):
        """What was typed in an open editor or a text field goes to the figure it was typed in, and a drag still held is given up."""
        self.canvas.cancel_drag()
        self.editors.finish()
        w = self.focusWidget()
        if isinstance(w, (QLineEdit, QPlainTextEdit, QAbstractSpinBox)) and w.hasFocus():
            w.clearFocus()   # (its editingFinished takes the value)

    def show_tick_editor(self, i: int, at: QPoint):
        self.editors.tick(i)

    def show_name_editor(self, i: int, at: QPoint):
        self.editors.name(i, at)

    def show_text_editor(self, role: Role, at: QPoint):
        self.editors.text(role, at)

    # ------------------------------------------------------------------------------------------------ questions

    def ask_straighten(self, delta: float):
        extra = "" if self.ws.project.display.is_identity else " Brightness & contrast will reach exports too."
        turn_off = f"Turn Off and Rotate {delta:+.2f}°"
        if dialogs.ask(self, "Turn off Keep original pixels to straighten?",
                       "Rotating resamples the gel, so the exported pixels will no longer be the originals. "
                       "The exports record the rotation, and your original file stays untouched." + extra,
                       (turn_off, "Cancel")) == turn_off:
            self.ws.confirm_straighten(delta)

    def ask_contrast_export(self):
        which = "the gel" if not self.ws.project.strips else self.ws.active_name
        turn_off = "Turn Off Keep Original Pixels"
        if dialogs.ask(self, "Use brightness & contrast in exports?",
                       f"Exports will show {which} at display range {self.ws.export_range_text()} instead of "
                       "its original values, like ImageJ's Apply. Each file records the range, and your original "
                       "file stays untouched. With Keep original pixels off you can also rotate and fill.",
                       (turn_off, "Cancel")) == turn_off:
            self.ws.set_strict(False)

    def confirm_changed_images(self) -> bool:
        """Before a figure is exported or copied: a gel's image no longer matches the SHA-256 taken when it was added."""
        lines = self.ws.changed_warnings()
        if not lines:
            return True
        return dialogs.ask(self, "A gel's image has changed", "\n".join(lines), ("Export Anyway", "Cancel")) == "Export Anyway"

    def ask_export_dpi(self, dpi: float):
        use = f"Use {int(dpi)} dpi"
        if dialogs.ask(self, "Resample the gel for PNG and TIFF?",
                       f"At {int(dpi)} dpi the gel's pixels are recalculated, so PNG and TIFF exports won't carry "
                       f"the original values (native is {self.ws.native_dpi} dpi). Your original file, PDF and SVG "
                       "are unaffected, and each PNG or TIFF records the resampling.",
                       (use, "Keep Native")) == use:
            self.ws.set_export_dpi(dpi)

    # ------------------------------------------------------------------------------------------------ files

    def adopt_image(self, path: Path):
        try:
            if is_project_path(path) or path.is_dir():
                self.ctl.open_path(path)
            elif self.ws.has_image:
                self.ctl.open_path(path)
            else:
                self.ws.adopt_image(path)
        except Exception as e:
            dialogs.warn(self, f"{path.name} could not be opened.\n\n{e}")

    def adopt_images(self, paths: list[Path]):
        """Images dropped on the window. Into the empty one the first starts the project and the others stack under it
        as more gels; into one that has an image they're opened as projects of their own, each in its own window."""
        self.ws.finish_open_edits()
        images = [x for x in paths if not (is_project_path(x) or x.is_dir() or is_zip_file(x))]   # a zip is one project of its own
        if self.ws.has_image or len(images) < 2 or len(images) != len(paths):
            self.adopt_image(paths[0])
            for path in paths[1:]:   # each of the others in a window of its own
                self.ctl.open_path(path)
            return
        try:
            failed = self.ws.adopt_images(images)
        except Exception as e:
            dialogs.warn(self, f"{images[0].name} could not be opened.\n\n{e}")
            return
        self.tell(failed)

    def _example(self):
        """Try an Example, in the empty window."""
        try:
            self.ws.start_from_example()
        except Exception as e:
            dialogs.warn(self, f"The example could not be opened.\n\n{e}")

    def tell(self, problems: list[str]):
        """What couldn't be done, in one box."""
        if problems:
            dialogs.warn(self, "\n\n".join(problems))

    def add_gel_dialog(self):
        """File › Add Gel…: more gels, or the other pieces of a cut membrane, at the bottom of the stack."""
        if not self.ws.has_image:
            return
        paths, _ = QFileDialog.getOpenFileNames(self, "Choose the gels to stack under this one, top first",
                                                self.ctl.last_dir(), IMAGE_FILTER)
        if paths:
            self.tell(self.ws.add_gels([Path(x) for x in paths]))

    def new_figure_dialog(self):
        """File › New Figure…: an image (or a LI-COR zip) becomes a new figure of this project, at the end, chosen."""
        if not self.ws.has_image:
            return
        path, _ = QFileDialog.getOpenFileName(self, "Choose the image for the new figure", self.ctl.last_dir(), OPEN_FILTER)
        if path:
            self.ctl.set_last_dir(Path(path).parent)
            self.ws.add_figure_from(Path(path))

    def add_overlay_dialog(self):
        """File > Add Overlay...: two gray scans of one membrane as one color gel, red and green."""
        ws = self.ws
        if not ws.has_image or not ws.can_add_overlay:
            return
        box = AddOverlayDialog(self, ws)
        if box.exec() == QDialog.DialogCode.Accepted:
            ws.add_overlay_choice(box.choice())

    def show_problem(self, title: str, message: str):
        """An alert for something that couldn't be done (Workspace.tell_problem)."""
        dialogs.warn(self, f"{title}\n\n{message}")

    def ask_second_channel(self):
        """A new project from a LI-COR scan whose other channel lies next to it: add it (and, when Settings say so, the overlay)?"""
        offer = self.ws.second_channel_offer
        if offer is None:
            return
        overlay = new_scans.adds_overlay(self.ws.settings)
        add = new_scans.add_button_title(overlay)
        if dialogs.ask(self, "Add the second channel?", new_scans.offer_message(offer.name, overlay), (add, "Not Now")) == add:
            self.ws.add_second_channel()
        else:
            self.ws.second_channel_offer = None

    def dragEnterEvent(self, e):
        if e.mimeData().hasUrls():
            e.acceptProposedAction()

    def dropEvent(self, e):
        paths = [Path(u.toLocalFile()) for u in e.mimeData().urls() if u.isLocalFile()]
        if paths:
            self.adopt_images(paths)

    def save(self) -> bool:
        if not self.ws.has_image:
            return False
        if self.ws.folder is None:
            return self.save_as()
        try:
            self.ws.save_to(self.ws.folder)
        except (OSError, ProjectError) as e:   # nothing was written: the window and its changes stay as they were
            dialogs.warn(self, f"Could not save.\n\n{e}")
            return False
        self.ctl.remember(self.ws.folder)
        return True

    def save_as(self) -> bool:
        if not self.ws.has_image:
            return False
        self.ws.finish_open_edits()
        folder = self.ws.folder
        name = folder.stem if folder and self.ws.figure_count > 1 else self.ws.project.title or Path(self.ws.project.image).stem
        start = str((folder.parent if folder else Path(self.ctl.last_dir())) / (file_stem(name) + EXTENSION))
        path, _ = QFileDialog.getSaveFileName(self, "Save GelScribe Project", start, f"GelScribe project (*{EXTENSION})")
        if not path:
            return False
        folder = Path(path)
        if folder.suffix.lower() != EXTENSION:
            folder = folder.with_name(folder.name + EXTENSION)
        if folder.exists() and not any((folder / n).exists() for n in (PROJECT_FILE, INDEX_FILE)) and any(folder.iterdir()):
            dialogs.warn(self, f"{folder.name} already exists and isn't a GelScribe project.")
            return False
        try:
            self.ws.save_to(folder)
        except (OSError, ProjectError) as e:
            dialogs.warn(self, f"Could not save.\n\n{e}")
            return False
        self.ctl.remember(folder)
        self.ctl.set_last_dir(folder.parent)
        return True

    def changeEvent(self, e):
        if e.type() == QEvent.Type.ActivationChange and not self.isActiveWindow() and hasattr(self, "canvas"):
            self.canvas.cancel_drag()   # another window or app came forward: the mouse isn't let go here
        super().changeEvent(e)

    def closeEvent(self, e):
        self.ws.finish_open_edits()
        if self.ws.has_image and self.ws.dirty:
            r = dialogs.ask(self, f"Save the changes to “{self.ws.title}”?",
                            "Your changes will be lost if you don't save them.", ("Save", "Don't Save", "Cancel"))
            keep = r == "Cancel"
            if r == "Save":
                try:
                    keep = not self.save()
                except Exception:   # whatever went wrong, the window and its changes stay
                    e.ignore()
                    raise
            if keep:
                e.ignore()
                return
        self._note_timer.stop()
        self.ws.dispose()
        self.ctl.closed(self)
        e.accept()

    def new_gel_with_labels(self):
        path, _ = QFileDialog.getOpenFileName(self, "Choose the next gel image. It gets this project's labels, titles, "
                                              "band names and ladder.", self.ctl.last_dir(), IMAGE_FILTER)
        if not path:
            return
        try:
            pkg = self.ws.package_for_new_gel(Path(path))
        except Exception as e:
            dialogs.warn(self, f"{Path(path).name} could not be opened.\n\n{e}")
            return
        self.ctl.new_window(pkg, opened_from=Path(path))

    # ------------------------------------------------------------------------------------------------ export, reuse

    def export(self, fmt: str):
        """The figure, or the gel on view alone, as a file."""
        ws = self.ws
        if not ws.has_image:
            return
        if ws.export_problem:   # before any question: no use asking about what can't be made
            self.show_problem("Can't export", ws.export_problem)
            return
        if not self.confirm_changed_images():
            return
        try:   # made before asking where to put it
            data = self._made(lambda: ws.export_bytes(fmt))
        except Exception as e:
            self.show_problem("Can't export", str(e))
            return
        filt = {"pdf": "PDF (*.pdf)", "tiff": "TIFF (*.tiff *.tif)", "png": "PNG (*.png)", "svg": "SVG (*.svg)"}[fmt]
        path, _ = QFileDialog.getSaveFileName(self, f"Export {fmt.upper()}",
                                              str(Path(self.ctl.last_export_dir()) / f"{file_stem(ws.export_base_name)}.{fmt}"), filt)
        if not path:
            return
        try:
            write_replacing(Path(path), data)
        except OSError as e:
            self.show_problem("Can't save the file", str(e))
            return
        self.ctl.set_last_export_dir(Path(path).parent)
        ws.say_done(f"Saved {Path(path).name}", [path])

    @staticmethod
    def _made(fn):
        QApplication.setOverrideCursor(Qt.CursorShape.WaitCursor)
        try:
            return fn()
        finally:
            QApplication.restoreOverrideCursor()

    def copy_figure(self):
        """Export › Copy Figure: the picture for other apps and the figure itself for GelScribe. Says why when the picture can't be made."""
        ws = self.ws
        if not ws.has_image:
            return
        if ws.export_problem:
            self.show_problem(f"Can't copy {ws.export_subject or 'the figure'}", ws.export_problem)
            return
        if not self.confirm_changed_images():
            return
        try:
            mime = self._made(ws.figure_mime)
            if not mime.hasFormat("application/pdf"):
                ws.export_bytes("pdf")   # (says why)
        except Exception as e:
            self.show_problem(f"Can't copy {ws.export_subject or 'the figure'}", str(e))
            return
        QApplication.clipboard().setMimeData(mime)
        ws.say_done(f"Copied {ws.export_subject or 'figure'}")

    def copy_whole_figure(self):
        """Ctrl+C on the column of figures."""
        self._made(lambda: self.ws.copy_figure(whole=True))

    def paste_figure(self):
        if self.ws.clipboard_has_figure():
            self.ws.paste_figure()
        else:
            self.show_message("Nothing to paste: copy a figure first.")

    def _typing_in(self):
        """The text field that has the focus, if one has: Copy and Paste are its own."""
        w = QApplication.focusWidget()
        return w if isinstance(w, (QLineEdit, QPlainTextEdit)) and w.window() in (self, QApplication.activePopupWidget()) else None

    def edit_copy(self):
        """Edit › Copy: the text selected in a field, else the figure, or the gel on view alone (from the column the whole figure)."""
        w = self._typing_in()
        if w is not None:
            w.copy()
        elif self.figures.hasFocus():
            self.copy_whole_figure()
        elif self.ws.has_image:
            self._made(self.ws.copy_figure)

    def edit_paste(self):
        """Edit › Paste: into a text field, else the copied figure as a new one; in an empty window it starts the project."""
        w = self._typing_in()
        if w is not None:
            w.paste()
        else:
            self.paste_figure()

    def copy_lane_labels(self):
        """The lane labels as the quick-label text, to paste into another gel or anywhere else."""
        self.ws.finish_open_edits()
        text = ql.shorthand(self.ws.project)
        if text:
            QApplication.clipboard().setText(text)
            self.ws.say_done("Copied lane labels")

    def paste_lane_labels(self):
        """Lane labels from the clipboard: quick-label text, or the label rows of copied labels."""
        md = QApplication.clipboard().mimeData()
        text = bytes(md.data(MIME)).decode("utf-8") if md.hasFormat(MIME) else md.text().strip()
        if not text or not self.ws.paste_lane_labels(text):
            self.show_problem("Nothing to paste", "Copy lane labels from a gel first.")

    def copy_labels(self):
        text = self.ws.scheme_text(positions=True)
        md = QMimeData()
        md.setData(MIME, QByteArray(text.encode("utf-8")))
        md.setText(text)
        QApplication.clipboard().setMimeData(md)
        self.ws.say_done("Copied labels: paste them into another gel's window")

    def paste_labels(self, positions: bool):
        md = QApplication.clipboard().mimeData()
        text = bytes(md.data(MIME)).decode("utf-8") if md.hasFormat(MIME) else md.text()
        if not text or not self.ws.paste_scheme(text, positions):
            self.show_message("Nothing to paste: copy labels from another gel first.")

    def about(self):
        dialogs.ask(self, "GelScribe", f"Version {__version__}<br>"
                    f"<a href='https://github.com/pratiman-de' style='color:{theme.C['link']}'>github.com/pratiman-de</a>"
                    "<br>Copyright © 2026 Pratiman De", ("OK",), title="About GelScribe", rich=True, icon_size=64)
