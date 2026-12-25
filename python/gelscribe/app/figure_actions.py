"""Several figures in one project: the workspace's side of the column of figures. Everything else in the window works on the chosen
figure (Workspace.project, image_data, strip_images); this keeps the others, and the commands that add, copy, rename, move, delete,
paste and export figures."""
from __future__ import annotations

import hashlib
import itertools
import os
import threading
from pathlib import Path
from typing import Optional

from PySide6.QtCore import QMimeData, QRunnable, Qt, QThreadPool, QTimer
from PySide6.QtGui import QGuiApplication, QImage, QPainter

from ..core import labels as ql
from ..core import render
from ..core import strips as stacked
from ..core.figures import CLIP_MIME, CLIP_TYPE, FigureError, FigureSet, clip_data, read_clip
from ..core.image import SourceImage, WorkingImage
from ..core.model import GelProject, clean_figure_name
from ..core.one_gel import one_gel_package
from ..core.package import GelPackage
from . import new_scans

_new_id = itertools.count(1).__next__

#: small pictures are made this many pixels wide at most (two pixels a point in the column), and this tall
THUMBNAIL_PIXELS = (260, 360)

#: the formats Export All Figures can write: title, extension
EXPORT_ALL_CHOICES = [("PDF", "pdf"), ("TIFF", "tiff"), ("PNG", "png"), ("SVG", "svg")]


class _Thumbnail(QRunnable):
    """Decodes one figure and lays it out for its small picture, off the UI thread. The picture itself is painted on the UI thread."""

    def __init__(self, uid: int, pkg: GelPackage, sources: dict, signal):
        super().__init__()
        self.uid, self.pkg, self.sources, self.signal = uid, pkg, sources, signal

    def run(self):
        fig = None
        try:
            fig = self._figure()
        except Exception:   # a gel's image that can't be read: a placeholder is shown
            pass
        try:
            self.signal.emit((self.uid, self.pkg.project, fig))
        except RuntimeError:   # the window was closed meanwhile
            pass

    def _figure(self):
        p, pkg = self.pkg.project, self.pkg

        def source(name, data):
            known = self.sources.get(name)
            return known if known is not None and known.data is data else SourceImage(data)
        main = source(p.image, pkg.image_data)
        strips = []
        for s in p.strips:
            try:
                strips.append(source(s.image, pkg.strip_images[s.image]))
            except Exception:
                strips.append(None)

        def figure(q):
            return stacked.StackedFigure(q, WorkingImage(main, q), [None if x is None else WorkingImage(x, q.strip_project(i + 1))
                                                                    for i, x in enumerate(strips)])
        f = figure(p)
        if f.strict_problem is not None:   # drawn processed, as a preview does
            q = p.copy()
            q.strict = False
            for s in q.strips:
                s.strict = False
            f = figure(q)
        gel = stacked.figure_image(f.main, f.strips, f.project, f.stack)
        w, h = THUMBNAIL_PIXELS
        k = min(w / f.layout.size[0], h / f.layout.size[1]) * f.layout.gel_rect.w / max(gel.shape[1], 1)   # its pixels a gel pixel
        step = max(1, int(0.5 / k)) if k > 0 else 1   # a big scan is thinned first, so little is left to do on the UI thread
        if step > 1:
            gel = gel[step // 2::step, step // 2::step]
        return f.layout, gel.copy()


def draw_thumbnail(lay, gel) -> Optional[QImage]:
    w, h = THUMBNAIL_PIXELS
    if lay.size[0] <= 0 or lay.size[1] <= 0:
        return None
    k = min(w / lay.size[0], h / lay.size[1])
    img = QImage(max(1, round(lay.size[0] * k)), max(1, round(lay.size[1] * k)), QImage.Format.Format_RGB32)
    img.fill(Qt.GlobalColor.white)
    p = QPainter(img)
    p.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.TextAntialiasing)
    p.scale(k, k)
    render.draw(p, lay, render.qimage(gel), smooth=True)
    p.end()
    return img


class FigureActions:
    """Mixed into Workspace."""

    def _init_figures(self, figures: Optional[FigureSet]) -> None:
        figures = figures if figures is not None else FigureSet([GelProject()])
        self._figs: list = list(figures.figures)   # every figure; the chosen one's place holds an older state of it (see project)
        self._images: dict = dict(figures.images)
        #: one id per figure, in the same order, never saved: how an undo step finds its figure after figures moved
        self.figure_ids: list = [_new_id() for _ in self._figs]
        self._current = 0
        #: the column of figures at the left is showing; view state for this window, never saved
        self.shows_figures = figures.count > 1   # a project with one figure starts without it
        self._load_figure()
        #: each figure's small picture by its id, once made; what each was made from
        self.thumbnails: dict = {}
        self._thumb_from: dict = {}
        self._thumb_running: set = set()
        self._thumb_timer = QTimer(self)   # the chosen figure's waits until it has stopped changing for a moment
        self._thumb_timer.setSingleShot(True)
        self._thumb_timer.setInterval(350)
        self._thumb_timer.timeout.connect(self.refresh_thumbnails)
        self._thumb_ready.connect(self._thumbnail_landed)

    def _load_figure(self) -> None:
        """The chosen figure's project and images from the list."""
        p = self._figs[self._current]
        self.project = p.copy()
        #: the chosen figure's first gel, byte for byte; None in an empty window
        self.image_data: Optional[bytes] = self._images.get(p.image) if p.image else None
        #: its stacked gels' images by file name
        self.strip_images: dict = {s.image: self._images[s.image] for s in p.strips if s.image in self._images}

    @property
    def figures(self) -> FigureSet:
        """Every figure and every image as they are now. The figures are the workspace's own: copy it before changing any."""
        figs = list(self._figs)
        figs[self._current] = self.project
        images = {**self._images, **self.strip_images}
        if self.image_data is not None:
            images[self.project.image] = self.image_data
        out = FigureSet(figs, images)
        out.prune()
        return out

    def _state(self, figures: Optional[FigureSet] = None, ids: Optional[list] = None):
        from .workspace import _State
        f = figures if figures is not None else self.figures
        return _State(list(f.figures), dict(f.images), list(ids if ids is not None else self.figure_ids))

    def _apply(self, s, show: Optional[int], replay: bool) -> None:
        """Makes s the project, working on figure show (an id; None: the one worked on now, if it is still there). The chosen gel stays
        chosen; an undo or redo also drops the selection, whose numbers may mean other ticks or names in the other state."""
        now = self.figure_ids[self._current]
        target = next((s.ids.index(i) for i in (show, now) if i in s.ids), min(self._current, len(s.ids) - 1))
        if not self._keep_lazy:
            self._lazy = False   # an undo, redo or loaded project: exact pixels
        listed = s.ids != self.figure_ids or len(s.figures) != len(self._figs)
        self._figs, self._images, self.figure_ids, self._current = list(s.figures), dict(s.images), list(s.ids), target
        self._load_figure()
        if s.ids[target] != now:
            self._figure_changed()
            return
        if replay:
            self.selection = None
            self.clear_notes()
            if not self.typing_quick:
                self.quick_labels = ql.shorthand(self.project)
        self._changed()
        if listed or replay:
            self.figures_changed.emit()
            self.view_changed.emit()

    def _push(self, name: str, project: GelProject) -> None:
        """The chosen figure as project, one undo step."""
        from .workspace import _Step
        before = self._state()
        figs = list(before.figures)
        figs[self._current] = project
        me = self.figure_ids[self._current]
        self.undo.push(_Step(self, before, _state_with(before, figs), name, me, me))

    def _push_figures(self, name: str, figures: FigureSet, ids: list, show: Optional[int], undo_show: int) -> None:
        from .workspace import _Step
        self.undo.push(_Step(self, self._state(), self._state(figures, ids), name, show, undo_show))

    def _replace_figure(self, pkg: GelPackage, name: str) -> None:
        """The chosen figure as pkg has it, images and all, one undo step."""
        self.close_gesture()
        figures = self.figures
        figures.figures = list(figures.figures)
        figures.replace(self._current + 1, pkg)
        me = self.figure_ids[self._current]
        self._push_figures(name, figures, self.figure_ids, me, me)

    def _figure_changed(self) -> None:
        """Another figure is on view (chosen, or an undo went to it): everything made from the last one goes, and the view starts over
        on the new one, fitted."""
        self._drop_job()
        self.source = self.working = self.dark = self.view_full = self.view_array = None
        self._image_key = self._view_key = self._stats_key = self._channel_stats_key = self._main_failed = None
        self._strip_cache, self._strip_failures, self._small = {}, {}, {}
        self._composed = (None, None)
        self._measure_cache = None
        self._gesture_start, self.typing_quick, self._lazy = None, False, False
        self._quick_pause.stop()
        self._active_uid, self._shows_gel, self.selection, self._crop_backup = None, False, None, None
        self.channel_choice, self.placing_unit, self.measure_reference = None, False, None
        self.clear_notes()
        if self.tool == "crop":
            self.tool = "select"
        self.quick_labels = ql.shorthand(self.project)
        self._changed()
        self.figures_changed.emit()
        self.view_changed.emit()
        self.zoom_request.emit("fit")

    # ------------------------------------------------------------------------------------------------ the figures

    @property
    def figure_count(self) -> int:
        return len(self._figs)

    @property
    def current_figure(self) -> int:
        """The chosen figure's number (from 1)."""
        return self._current + 1

    def figure_name(self, n: int) -> str:
        """Its own name, else its title, else "Figure N"."""
        figs = list(self._figs)
        figs[self._current] = self.project
        return FigureSet(figs).name(n)

    @property
    def figure_place_text(self) -> Optional[str]:
        return f"Figure {self.current_figure} of {self.figure_count}" if self.figure_count > 1 else None

    @property
    def project_name(self) -> str:
        """The project's name as files are named after it."""
        return self.folder.stem if self.folder else "Untitled"

    def show_figures(self, on: bool) -> None:
        self.shows_figures = on
        self._start_thumbnails()
        self.view_changed.emit()

    def select_figure(self, n: int) -> None:
        """Works on figure n (from 1) from now on: the canvas, the tools, the inspector and exports. Not an undo step."""
        if not 1 <= n <= self.figure_count or n == self.current_figure:
            return
        self.finish_open_edits()   # what was typed goes to the figure it was typed in
        s = self._state()
        self._apply(s, s.ids[n - 1], replay=False)

    def add_figure_from(self, path: Path) -> Optional[int]:
        """A new figure from an image file or a LI-COR zip, at the end, chosen; one undo step. A LI-COR scan's other channel is offered
        as it is for a new project. Returns its number, None (and an alert) when the file can't be used."""
        path = Path(path)
        try:
            pkg = new_scans.new_package(path, self.settings)
        except Exception as e:
            self.tell_problem("Can't add the figure", f"{path.name}: {e}")
            return None
        n = self.add_figure(pkg)
        self.look_for_second_channel(path)
        self.say(self.opening_note([(path.name, self.image_data)]))
        return n

    def add_figure(self, pkg: GelPackage, name: Optional[str] = None, step: str = "Add Figure", as_new: bool = True) -> int:
        """Adds a one-figure package as the last figure and chooses it, with the column showing. as_new False: a figure that was made
        before (a pasted one) comes in as it is, whatever the settings for new gels say."""
        self.finish_open_edits()
        figures = self.figures.copy()
        n = figures.add_figure(new_scans.adjusted(pkg, 0, self.settings) if as_new else pkg, name)
        uid = _new_id()
        self.shows_figures = True
        ready = bool(pkg.project.lanes.dividers)   # an image without lanes is made ready first
        self.tool, self.inspector_tab = ("lanes", "labels") if ready else ("select", "figure")
        self._push_figures(step, figures, [*self.figure_ids, uid], uid, self.figure_ids[self._current])
        self._note_images()
        return n

    def duplicate_figure(self, n: Optional[int] = None) -> None:
        """A copy of figure n (the chosen one by default) with its gels, right after it, chosen."""
        n = n or self.current_figure
        self.finish_open_edits()
        figures = self.figures.copy()
        m = figures.duplicate_figure(n)
        ids, uid = list(self.figure_ids), _new_id()
        ids.insert(m - 1, uid)
        self.shows_figures = True
        self._push_figures("Duplicate Figure", figures, ids, uid, self.figure_ids[self._current])

    def delete_figure(self, n: Optional[int] = None) -> None:
        """Takes figure n out; the one that takes its place (else the one before) is chosen. Never the last one; undo brings it back."""
        n = n or self.current_figure
        if self.figure_count < 2 or not 1 <= n <= self.figure_count:
            return
        self.finish_open_edits()
        figures, ids = self.figures.copy(), list(self.figure_ids)
        figures.remove_figure(n)
        gone = ids.pop(n - 1)
        show = ids[min(n - 1, len(ids) - 1)] if n == self.current_figure else self.figure_ids[self._current]
        self._push_figures("Delete Figure", figures, ids, show, gone)

    def move_figure(self, src: int, dst: int) -> None:
        """Moves figure src to place dst (from 1). The chosen figure stays chosen."""
        count = self.figure_count
        if src == dst or not (1 <= src <= count and 1 <= dst <= count):
            return
        self.finish_open_edits()
        figures, ids = self.figures.copy(), list(self.figure_ids)
        figures.move_figure(src, dst)
        ids.insert(dst - 1, ids.pop(src - 1))
        me = self.figure_ids[self._current]
        self._push_figures("Move Figure", figures, ids, me, me)

    def rename_figure(self, n: int, name: str) -> None:
        """Figure n's name (empty: its title, else its number). The name it already goes by changes nothing: a figure named by its title
        or its number stays named so. The window stays on the figure it shows."""
        if not 1 <= n <= self.figure_count or clean_figure_name(name) == self.figure_name(n):
            return
        self.finish_open_edits()
        figures = self.figures.copy()
        before = figures.figures[n - 1].figure_name
        figures.rename(n, name)
        if figures.figures[n - 1].figure_name != before:
            self._push_figures("Rename Figure", figures, self.figure_ids, None, self.figure_ids[n - 1])

    # ------------------------------------------------------------------------------------------------ small pictures

    def _start_thumbnails(self) -> None:
        if self.shows_figures:
            self._thumb_timer.start(0)
            self._thumb_timer.setInterval(350)

    def refresh_thumbnails(self) -> None:
        """Makes the small picture of every figure that has none yet or has changed since its was made, off the UI thread. The gels of
        the chosen figure are not decoded again."""
        if not self.shows_figures or not self.has_image:
            return
        alive = set(self.figure_ids)
        self.thumbnails = {k: v for k, v in self.thumbnails.items() if k in alive}
        self._thumb_from = {k: v for k, v in self._thumb_from.items() if k in alive}
        if self._gesture_start is not None:   # a drag changes it many times a second: when it is over
            self._thumb_timer.start()
            return
        figures = self.figures
        known = {}
        if self.source is not None:
            known[self.project.image] = self.source
        for s in self.project.strips:
            c = self._strip_cache.get(self._cache_key(s))
            if c is not None:
                known[s.image] = c["source"]
        for i, uid in enumerate(self.figure_ids):
            p = figures.figures[i]
            if uid in self._thumb_running or self._thumb_from.get(uid) == p:
                continue
            pkg = figures.package(i + 1)
            if not pkg.image_data:
                continue
            pkg.project = p.copy()
            self._thumb_running.add(uid)
            QThreadPool.globalInstance().start(_Thumbnail(uid, pkg, known, self._thumb_ready))

    def _thumbnail_landed(self, result) -> None:
        uid, project, made = result
        self._thumb_running.discard(uid)
        if uid in self.figure_ids:
            self.thumbnails[uid] = draw_thumbnail(*made) if made is not None else None
            self._thumb_from[uid] = project
            self.figures_changed.emit()
        self._thumb_timer.start()   # it may have changed again meanwhile

    # ------------------------------------------------------------------------------------------------ the clipboard

    @staticmethod
    def clipboard_has_figure() -> bool:
        mime = QGuiApplication.clipboard().mimeData()
        return mime is not None and any(mime.hasFormat(f) for f in (CLIP_MIME, CLIP_TYPE))

    def figure_mime(self, picture: bool = True) -> QMimeData:
        """What Copy puts on the clipboard: the chosen figure for GelScribe (with one gel on view a one-gel figure of that gel with the
        figure's labels), and unless picture is False the PDF and PNG for other apps, as far as they can be made."""
        g = self.active_strip
        pkg = self.package()
        name = self.figure_name(self.current_figure)
        if self.shows_gel:
            name = f"{name} - {self.gel_name(g)}"
            pkg = one_gel_package(pkg, g, name)
        mime = QMimeData()
        data = clip_data(pkg, name)
        for f in dict.fromkeys((CLIP_MIME, CLIP_TYPE)):
            mime.setData(f, data)
        if picture:
            try:
                mime.setData("application/pdf", self.export_bytes("pdf"))
                mime.setImageData(QImage.fromData(self.export_bytes("png")))
            except Exception:   # a figure that can't be exported still pastes into GelScribe
                pass
        return mime

    def copy_figure(self, whole: bool = False) -> bool:
        """Ctrl+C on the column or the canvas: the chosen figure, for GelScribe and as a picture for other apps; on the canvas with one
        gel on view, that gel alone. whole: the whole figure whatever is on view (the column copies figures). False when there is
        nothing to copy."""
        if not self.has_image:
            return False
        if whole and self.shows_gel:
            self.show_figure()   # what is copied is what is on view
        self.finish_quick_labels(normalize=False)
        try:
            mime = self.figure_mime()
        except Exception as e:
            self.tell_problem("Can't copy the figure", str(e))
            return False
        QGuiApplication.clipboard().setMimeData(mime)
        self.say_done(f"Copied {self.export_subject or 'figure'}" + ("" if mime.hasImage() else ", without a picture for other apps"))
        return True

    def paste_figure(self) -> Optional[int]:
        """The figure on the clipboard becomes the last figure of this project, chosen, one undo step; in an empty window it starts the
        project. It keeps its own name if it had one, else its title names it here too. When it can't be pasted an alert says why."""
        mime = QGuiApplication.clipboard().mimeData()
        try:
            f = next((f for f in (CLIP_MIME, CLIP_TYPE) if mime is not None and mime.hasFormat(f)), None)
            pkg, _name = read_clip(bytes(mime.data(f)) if f else b"")
        except FigureError as e:
            self.tell_problem("Can't paste the figure", str(e))
            return None
        if self.has_image:
            return self.add_figure(pkg, pkg.project.figure_name, "Paste Figure", as_new=False)
        self.finish_open_edits()
        self.shows_figures = True
        self.adopt_package(pkg, "Paste Figure", as_new=False)
        self.zoom_request.emit("fit")
        return 1

    # ------------------------------------------------------------------------------------------------ Export All Figures

    @property
    def export_all_formats(self) -> list:
        """The formats Export All Figures writes, as the user last chose them (PDF and PNG at first)."""
        saved = self.settings.value("exportAllFormats", ["pdf", "png"])
        saved = [saved] if isinstance(saved, str) else saved or []   # (an .ini file gives a list of one back as text)
        return [ext for _t, ext in EXPORT_ALL_CHOICES if ext in saved]

    def set_export_all_formats(self, formats: list) -> None:
        self.settings.setValue("exportAllFormats", list(formats))

    def export_all_targets(self, folder: Path, formats: list) -> list:
        """(figure number, format, file) for every file Export All Figures writes into folder: "<project> - <figure>.<ext>"."""
        return [(i + 1, f, Path(folder) / f"{stem}.{f}") for i, stem in enumerate(self.figures.export_stems(self.project_name)) for f in formats]

    @property
    def guessed_figures_note(self) -> Optional[str]:
        """Which figures would print ladder sizes that are still guesses; None when none would."""
        out = []
        for i, p in enumerate(self.figures.figures):
            if p.ladder is not None and any(b.auto and b.size is not None and not b.ignore for b in p.ladder.bands):
                out.append(str(i + 1))
        if not out:
            return None
        return "Ladder sizes are still guesses in figure" + (f" {out[0]}." if len(out) == 1 else f"s {', '.join(out[:-1])} and {out[-1]}.")

    @property
    def changed_figure_warnings(self) -> list:
        """The gels of every figure whose image no longer matches the fingerprint taken when it was added, each as "Figure 2 (name):
        Warning: ...". Made from the files' bytes, nothing is decoded."""
        figures = self.figures
        sums = {k: hashlib.sha256(d).hexdigest() for k, d in figures.images.items()}
        out = []
        for i, p in enumerate(figures.figures):
            shas = [sums.get(n) for n in [p.image, *(s.image for s in p.strips)]]
            out += [f"Figure {i + 1} ({figures.name(i + 1)}): {w}" for w in render.changed_warnings(p, shas)]
        return out

    def export_all(self, folder: Path, formats: list) -> tuple:
        """Writes every figure in formats into folder, as Export does for one. A figure that can't be exported is left out and said why;
        a file that is one of the project's original images is never written over. Returns (files written, problems)."""
        self.finish_open_edits()
        self.settle()
        folder = Path(folder)
        written, problems = [], []
        try:
            folder.mkdir(parents=True, exist_ok=True)
        except OSError as e:
            return [], [str(e)]
        figures = self.figures
        originals = figures.original_hashes
        targets = self.export_all_targets(folder, formats)
        for n in range(1, figures.count + 1):
            label = f"Figure {n} ({figures.name(n)})"
            try:
                if n == self.current_figure and self.working is not None:
                    fig = stacked.StackedFigure(self.project, self.working, self.strip_workings)
                else:
                    pkg = figures.package(n)
                    fig = stacked.StackedFigure(pkg.project, WorkingImage(stacked.main_image(pkg), pkg.project),
                                                stacked.strip_images(pkg, tolerant=True))
                if fig.unreadable:
                    raise ValueError(fig.unreadable)
                if fig.strict_problem:
                    raise ValueError(f"The gels that keep their original pixels must be stored the same way, but {fig.strict_problem}. "
                                     "Turn off Keep original pixels for a gel to export.")
                for _n, fmt, path in [t for t in targets if t[0] == n]:
                    data = fig.export(fmt)
                    if path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() in originals:
                        problems.append(f"{label}: won't write over {path.name}: it's an original image")
                        continue
                    write_replacing(path, data)
                    written.append(path)
            except Exception as e:
                problems.append(f"{label}: {e}")
        return written, problems


def _state_with(s, figures: list):
    from .workspace import _State
    return _State(figures, s.images, s.ids)


def write_replacing(path: Path, data: bytes) -> None:
    """Writes a file whole or not at all: a copy beside it takes its place once it is complete."""
    tmp = path.with_name(f".{path.name}.{os.getpid()}-{threading.get_ident()}.part")
    try:
        tmp.write_bytes(data)
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()
