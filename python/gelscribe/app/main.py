"""Starting GelScribe: one window per project, files from the command line (Windows' "Open with"), recent files."""
from __future__ import annotations

import sys
import traceback
from datetime import datetime
from pathlib import Path
from typing import Optional

from PySide6.QtCore import QTimer
from PySide6.QtWidgets import QApplication, QFileDialog

from .. import __version__
from ..core.figures import FigureSet
from ..core.package import INDEX_FILE, PROJECT_FILE, GelPackage, is_image_path, is_project_path
from . import dialogs, keys, new_scans, settings, theme
from .updates import UpdateController
from .window import OPEN_FILTER, MainWindow, app_icon
from .workspace import Workspace


class Controller:
    def __init__(self, app: QApplication):
        self.app = app
        self.windows: list[MainWindow] = []
        self.settings = settings()
        self._settings_dialog = None
        self.updates = UpdateController(self.settings, self.front_window)
        keys.guard_altgr(app)

    # windows
    def new_window(self, package: "GelPackage | FigureSet | None" = None, folder: Optional[Path] = None,
                   opened_from: Optional[Path] = None) -> MainWindow:
        """opened_from: the image file a new project was made from: what there is to know about it is said, and its other channel is
        looked for (a LI-COR scan)."""
        ws = Workspace(package, folder)
        w = MainWindow(self, ws)
        self.windows.append(w)
        if self.windows[:-1]:
            prev = self.windows[-2]
            w.move(prev.pos().x() + 28, prev.pos().y() + 28)
        w.show()
        w.raise_()
        w.activateWindow()
        if opened_from is not None:
            ws.choose_tab("figure")   # the image first, then what goes on it
            ws.say_what_opened()
            ws.look_for_second_channel(opened_from)   # in the background, once the window is up
        return w

    def front_window(self) -> Optional[MainWindow]:
        active = self.app.activeWindow()
        return active if active in self.windows else (self.windows[-1] if self.windows else None)

    def check_for_updates(self):
        """Help > Check for Updates...: now, even when the automatic check is off."""
        self.updates.check(manual=True)

    def nothing_unsaved(self) -> bool:
        return not any(w.ws.dirty for w in self.windows)

    def closed(self, w: MainWindow):
        if w in self.windows:
            self.windows.remove(w)

    def quit(self):
        for w in list(self.windows):
            if not w.close():
                return
        self.app.quit()

    def show_settings(self):
        """Edit › Settings…: one window for every document."""
        from .keys import SettingsDialog
        if self._settings_dialog is None:
            self._settings_dialog = SettingsDialog()
        self._settings_dialog.show()
        self._settings_dialog.raise_()
        self._settings_dialog.activateWindow()

    def set_appearance(self, mode: str):
        """View › Appearance: dark (the default) or light, for every window, remembered for next time."""
        self.settings.setValue("appearance", mode)
        theme.apply(self.app, mode)
        for w in self.windows:
            w.retheme()

    def _empty_window(self) -> Optional[MainWindow]:
        return next((w for w in self.windows if not w.ws.has_image and not w.ws.undo.count()), None)

    # files
    def open_path(self, path: Path):
        path = Path(path)
        try:
            if path.is_dir() or is_project_path(path):
                folder = GelPackage.project_folder(path)
                for w in self.windows:   # already open: bring it forward
                    if w.ws.folder and w.ws.folder.resolve() == folder.resolve():
                        w.raise_()
                        w.activateWindow()
                        return
                figures = FigureSet.read(folder)
                empty = self._empty_window()
                if empty is not None:
                    empty.close()
                self.new_window(figures, folder)
                self.remember(folder)
            elif is_image_path(path) or path.is_file():
                # an image starts a new untitled project; the image itself is never the document
                empty = self._empty_window()
                if empty is not None:
                    empty.ws.adopt_image(path)
                    empty.raise_()
                else:
                    self.new_window(new_scans.new_package(path, self.settings), opened_from=path)
            self.set_last_dir(path.parent)
        except Exception as e:
            dialogs.warn(None, f"{path.name} could not be opened.\n\n{e}")

    def open_example(self):
        """File › Open Example: a new untitled copy of the finished figure that comes with the app."""
        w = self._empty_window() or self.new_window()
        w._example()
        w.raise_()
        w.activateWindow()

    def open_dialog(self):
        path, _ = QFileDialog.getOpenFileName(
            None, "Open", self.last_dir(),
            f"GelScribe projects and images ({PROJECT_FILE} {INDEX_FILE} *.png *.tif *.tiff *.jpg *.jpeg *.zip);;"
            f"GelScribe projects ({PROJECT_FILE} {INDEX_FILE});;{OPEN_FILTER}")
        if path:
            self.open_path(Path(path))

    def open_folder_dialog(self):
        path = QFileDialog.getExistingDirectory(None, "Open a .gelscribe project folder", self.last_dir())
        if path:
            self.open_path(Path(path))

    # remembered places
    def recent(self) -> list[str]:
        return [p for p in (self.settings.value("recentProjects", [], type=list)) if Path(p).exists()][:10]

    def remember(self, folder: Path):
        lst = [str(folder)] + [p for p in self.recent() if p != str(folder)]
        self.settings.setValue("recentProjects", lst[:10])

    def last_dir(self) -> str:
        return str(self.settings.value("lastDir", str(Path.home())))

    def set_last_dir(self, d: Path):
        self.settings.setValue("lastDir", str(d))

    def last_export_dir(self) -> str:
        return str(self.settings.value("lastExportDir", self.last_dir()))

    def set_last_export_dir(self, d: Path):
        self.settings.setValue("lastExportDir", str(d))


def log_errors() -> Path:
    """Without a console (pythonw), unexpected errors go to GelScribe.log next to the settings file, and the first one
    in a session says where. Qt carries on after an error in a click or a repaint."""
    log = Path(settings().fileName()).with_name("GelScribe.log")
    told = []

    def tell(value):
        dialogs.warn(None, f"Something went wrong: {value}\n\nThe details are in {log}")

    def hook(kind, value, tb):
        text = "".join(traceback.format_exception(kind, value, tb))
        if sys.stderr:
            sys.stderr.write(text)
        try:
            log.parent.mkdir(parents=True, exist_ok=True)
            with open(log, "a", encoding="utf-8") as f:
                f.write(f"--- {datetime.now():%Y-%m-%d %H:%M:%S}, GelScribe {__version__}, {sys.platform}\n{text}\n")
        except OSError:
            pass
        if not told and QApplication.instance() is not None:
            told.append(True)
            QTimer.singleShot(0, lambda: tell(value))   # from the event loop, not from inside a paint
    sys.excepthook = hook
    return log


def run(argv: Optional[list[str]] = None) -> int:
    argv = list(sys.argv if argv is None else argv)
    if sys.platform == "win32":   # its own taskbar icon, not Python's
        try:
            import ctypes
            ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID("GelScribe.GelScribe")
        except Exception:
            pass
    app = QApplication(argv)
    app.setApplicationName("GelScribe")
    app.setOrganizationName("GelScribe")
    app.setApplicationVersion(__version__)
    if sys.platform.startswith("linux"):   # the name of its menu entry (bootstrap.menu_entry), for the dock's icon
        app.setDesktopFileName("gelscribe")
    app.setWindowIcon(app_icon())
    theme.apply(app, str(settings().value("appearance", "dark")))
    log_errors()
    ctl = Controller(app)
    app._controller = ctl   # keep it alive
    files = [Path(a) for a in argv[1:] if not a.startswith("-")]
    if files:
        for f in files:
            ctl.open_path(f)
    if not ctl.windows:
        ctl.new_window()
    ctl.updates.start(ctl.nothing_unsaved, ctl.quit)   # checks in the background, at most once a day, only when that is on
    app.aboutToQuit.connect(ctl.updates.stop)
    return app.exec()
