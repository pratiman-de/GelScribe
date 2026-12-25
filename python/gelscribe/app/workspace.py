"""One open project: its document, undo history, image caches and every edit the window can make."""
from __future__ import annotations

import hashlib
import math
import re
import copy
from dataclasses import astuple, dataclass
from functools import partial
from pathlib import Path
from types import SimpleNamespace
from typing import Callable, Optional

import threading

from PySide6.QtCore import QObject, QRunnable, Qt, QThreadPool, QTimer, Signal
from PySide6.QtGui import QImage, QUndoCommand, QUndoStack

from ..core import edit_notes
from ..core import labels as ql
from ..core import ladders as lib
from ..core import links
from ..core import ops
from ..core import render
from ..core import strips as stacked
from ..core.detect import snap_band
from ..core.image import UNREADABLE, ImageError, SourceImage, WorkingImage
from ..core.figures import FigureSet
from ..core.licor_zip import is_zip_file, read_licor_zip
from ..core.layout import FigureLayout, gel_width_for_page, guessed_ladder_sizes, lane_label_overlap, layout as make_layout
from ..core.model import (SIDE_SCALES, BandAnnotation, ChannelLevels, DisplayChannels, DisplaySettings, GelProject, LabelGroup, LabelRow, Ladder, LaneDivider,
                          PixelRect, Role, ValueScale, flip_mirrors, format_size, parse_separator, separator_gray, separator_rgb, sround)
from ..core.overlay import note as overlay_note
from ..core.package import GelPackage, is_gelscribe_folder, is_plain_name, name_key, names_in, opening_notes
from ..core.scheme import LabelScheme
from ..core.tilt import tilt_inside
from . import example, new_scans, settings
from .figure_actions import FigureActions
from .measure import MeasureActions

TOOLS = [  # id, title, key, hint; in the order of the inspector's tabs: the image is made ready first, then what goes on it
    ("select", "Select", "V", "Click a label to edit · drag to move"),
    ("straighten", "Straighten", "R", "Drag along a band row or a lane edge · the image turns to level it"),
    ("crop", "Crop", "C", "Drag edges or corners · Enter keeps it · Esc puts it back"),
    ("lanes", "Lane Dividers", "L", "Click between lanes · drag an end to tilt · drag above the gel to group lanes · Alt-click to delete"),
    ("ladder", "Ladder Ticks", "K", "Click a ladder band · snaps to its center (Alt = free)"),
    ("names", "Band Names", "N", "Click a band to name it · snaps to its center (Alt = free)"),
    ("measure", "Measure", "M", "Click a band to box it · drag to draw a box · Alt-click to delete"),
    ("pan", "Pan", "H", "Drag to move · Ctrl+scroll or pinch to zoom"),
]
TOOL_TITLE = {t[0]: t[1] for t in TOOLS}
TOOL_HINT = {t[0]: t[3] for t in TOOLS}
FULL_IMAGE_TOOLS = ("crop", "straighten")
TOOL_TAB = {"lanes": "labels", "ladder": "ladder", "names": "names", "measure": "measure", "crop": "figure", "straighten": "figure"}


def display_key(d: DisplaySettings) -> tuple:
    """What of a gel's display settings its screen image depends on, for the view cache keys: a colour gel's own channel
    ranges too, or a change to one of them would not redraw."""
    def one(l: Optional[ChannelLevels]):
        return None if l is None else (l.black, l.white, l.invert)
    c = d.channels
    return (d.black, d.white, d.gamma, d.invert, one(c.red), one(c.green), one(c.blue))


#: the channels Brightness & Contrast can work on for a colour gel: id, title, index (0 red, 1 green, 2 blue; None for All)
CONTRAST_CHANNELS = [("all", "All", None), ("red", "Red", 0), ("green", "Green", 1), ("blue", "Blue", 2)]
CHANNEL_INDEX = {key: i for key, _title, i in CONTRAST_CHANNELS}
CHANNEL_TITLE = {key: title for key, title, _i in CONTRAST_CHANNELS}


@dataclass(frozen=True)
class AngleGuess:
    """What Suggest Angle found for a gel, as it was then."""
    turn: Optional[float]   # the turn that would level it; None when there is nothing to turn
    note: str
    of: tuple               # the gel and its picture (_crop_now, without the crop)


@dataclass(frozen=True)
class OverlayCandidate:
    """A gel an overlay can be made from: a gray gel that can be read, by its place in the stack (from 0 at the top) and its
    size as stored in its file."""
    place: int
    strip: Optional[int]   # None = the gel with the lanes, else its number in strips
    image: str
    width: int
    height: int

    @property
    def title(self) -> str:
        """As the Gels list names it."""
        return f"Gel {self.place + 1} \u00b7 {self.image}"


@dataclass
class OverlayChoice:
    """The two gels chosen in the Add Overlay dialog, by place in the stack."""
    red: int
    green: int


@dataclass(frozen=True)
class SecondChannelOffer:
    """A LI-COR scan's other channel, read and checked, waiting for an answer."""
    name: str
    data: bytes
    this_is_red: bool   # the project's own gel is the 700 channel (red); the offered one is then green


def second_channel(file_name: str) -> Optional[tuple[str, bool]]:
    """For a LI-COR raw scan's file name (X_700.TIF, x_800.tif, any case): the other channel's file name, and whether this one
    is the 700 channel (red in the overlay). None for any other name."""
    p = Path(file_name)
    stem, ext = p.stem, p.suffix
    if stem.endswith("_700"):
        red = True
    elif stem.endswith("_800"):
        red = False
    else:
        return None
    if len(stem) <= 4:   # a name, then the channel
        return None
    return stem[:-3] + ("800" if red else "700") + ext, red


def _disk_sibling(folder: Path, sibling: str) -> Optional[tuple[str, bytes]]:
    """A scan's other channel from beside it on disk, under the name as the disk has it (X_800.tif next to X_700.TIF)."""
    try:
        names = [x.name for x in folder.iterdir()]
    except OSError:
        names = []
    name = next((n for n in names if n.lower() == sibling.lower()), sibling)
    return name, (folder / name).read_bytes()


def _zip_sibling(zip_path: Path) -> Optional[tuple[str, bytes]]:
    """The 800 channel of a LI-COR zip whose 700 channel is the project's gel (a zip with no 700 has nothing to add)."""
    scan = read_licor_zip(Path(zip_path).read_bytes(), Path(zip_path).name)
    return scan.c800 if scan.c700 is not None else None


class _Sibling(QRunnable):
    """Reads and checks a scan's other channel off the UI thread (see Workspace.look_for_second_channel). fetch gives its name
    and bytes, from disk or from a zip."""

    def __init__(self, fetch, size: tuple[int, int], image: str, this_is_red: bool, signal):
        super().__init__()
        self.fetch, self.size, self.image, self.this_is_red, self.signal = fetch, size, image, this_is_red, signal

    def run(self):
        try:
            found = self.fetch()
            if found is None:
                return
            name, data = found
            other = SourceImage(data)
            if not (other.counts_from_float and other.channels == 1 and (other.width, other.height) == self.size):
                return
            offer = SecondChannelOffer(name, data, self.this_is_red)
        except Exception:   # no such file, no permission, not an image, another size: nothing is offered, nothing said
            return
        try:
            self.signal.emit((self.image, offer))
        except RuntimeError:   # the window was closed meanwhile
            pass


class _Job:
    """One background build of exact pixels for a project's angles (see Workspace.build_exact)."""

    def __init__(self, project: GelProject):
        self.project = project
        self.cancel = threading.Event()
        self.done = threading.Event()
        self.main = None
        self.strips: list = []
        self.main_out = None
        self.strip_out: list = []
        self.error: Optional[BaseException] = None


class _Run(QRunnable):
    def __init__(self, job: _Job, signal):
        super().__init__()
        self.job, self.signal = job, signal

    def run(self):
        job, p = self.job, self.job.project
        try:
            source, wanted = job.main
            if wanted and not job.cancel.is_set():
                w = WorkingImage(source, p)
                dark_box: list = []
                side = threading.Thread(target=lambda: dark_box.append(w.darkness(p.display.bands_dark)))
                side.start()   # (the snapping map is independent of the picture: made alongside it)
                view = w.view_image(p, p.view_enhance) if not job.cancel.is_set() else None
                side.join()
                dark = dark_box[0]
                key = (id(source.data), p.strict, p.rotate_deg, p.fill_padding, p.fill_mode, p.fill_value,
                       p.display.bands_dark, p.turn, p.flip)
                job.main_out = (w, dark, key, view)
            for k, old in job.strips:
                if job.cancel.is_set():
                    break
                s = p.strips[k - 1]
                w = WorkingImage(old["source"], p.strip_project(k))
                d = s.display
                key = (old["key"][0], p.is_strict(k), s.rotate_deg, s.turn, p.fill_padding, p.fill_mode, p.fill_value,
                       d.bands_dark, s.flip)
                c = {"key": key, "source": old["source"], "working": w, "dark": w.darkness(d.bands_dark),
                     "view": w.view_image(p.strip_project(k)), "qview": None, "gel": Workspace._cache_key(s),
                     "rot": 0.0 if p.is_strict(k) else s.rotate_deg}
                c["view_key"] = (key, display_key(d))
                job.strip_out.append((k, c))
        except BaseException as e:   # (the main thread goes on with the exact pixels made there)
            job.error = e
        job.done.set()
        try:
            self.signal.emit(job)
        except RuntimeError:   # the window was closed meanwhile
            pass


@dataclass
class _State:
    """Everything an undo step puts back: the figures, their images and one id per figure. Never changed once made."""
    figures: list
    images: dict
    ids: list


class _Step(QUndoCommand):
    """One undo step: the project before and after it. show: the figure (its id) to work on after it (None: the one worked on now);
    undo_show: the figure the step changed, worked on when it is undone or redone, so that is always seen."""

    def __init__(self, ws: "Workspace", before: _State, after: _State, name: str, show, undo_show):
        super().__init__(name)
        self.ws, self.before, self.after, self.show, self.undo_show = ws, before, after, show, undo_show
        self._done = False   # the first redo is the edit itself; later ones replay it

    def redo(self):
        self.ws._apply(self.after, (self.show or self.undo_show) if self._done else self.show, replay=self._done)
        self._done = True

    def undo(self):
        self.ws._apply(self.before, self.undo_show, replay=True)


class _Steps(QUndoStack):
    """The undo stack. What is being typed or dragged becomes a step of its own first, so Undo takes back that and not the step
    before it too."""

    def __init__(self, ws: "Workspace"):
        super().__init__(ws)
        self.ws = ws

    def undo(self):
        self.ws.finish_open_edits()
        super().undo()

    def redo(self):
        self.ws.finish_open_edits()
        super().redo()


#: set_strict's default: the gel that is chosen
_CHOSEN = object()
#: the longest side of the small copy of a gel's picture that is turned while its angle is being changed
PREVIEW_SIDE = 1000


class Workspace(FigureActions, MeasureActions, QObject):
    changed = Signal()            # the project (or image) changed: repaint, refresh panels
    view_changed = Signal()       # tool, tab, guides, inspector
    message = Signal(str)         # a warning to show
    ask_straighten = Signal(float)    # a straighten waiting for Strict to go off
    ask_contrast_export = Signal()
    ask_export_dpi = Signal(float)
    zoom_request = Signal(str)    # "fit", "actual", "in", "out"
    _built = Signal(object)       # a background build of exact pixels finished (from its thread)
    _sibling_read = Signal(object)    # a scan's other channel was read and checked (from its thread)
    problem_raised = Signal(str, str)   # an alert's title and message (see tell_problem)
    second_channel_offered = Signal()   # a LI-COR scan's other channel can be added: ask (see second_channel_offer)
    said = Signal(str, float, list)   # a note for the status pill: its text, the seconds it stays, the files it saved (see say)
    reveal = Signal(str)          # a card of the Figure tab to open and scroll to: "contrast", "rotate", "crop", "pixels"
    figures_changed = Signal()    # a figure was added, removed, moved or renamed, or another one is chosen
    _thumb_ready = Signal(object)     # a figure's small picture has its pixels (from its thread)

    def __init__(self, package: "GelPackage | FigureSet | None" = None, folder: Optional[Path] = None):
        """package: a project with all its figures, or one figure's package; None is an empty window."""
        super().__init__()
        self.settings = settings()
        figures = package if isinstance(package, FigureSet) else FigureSet.of(package) if package is not None else None
        self._init_figures(figures)
        self._active_uid: Optional[str] = None   # the gel the Figure tab works on; see active_strip
        #: the channel Brightness & Contrast works on, for the colour gel it was chosen on: (the gel's key, a CONTRAST_CHANNELS
        #: id). View state, never saved (see contrast_channel).
        self.channel_choice: Optional[tuple[str, str]] = None
        #: the last alert told with tell_problem: (title, message)
        self.problem: Optional[tuple[str, str]] = None
        #: a LI-COR scan's other channel, found next to the file a new project was made from, waiting for Add Both or Not Now
        self.second_channel_offer: Optional[SecondChannelOffer] = None
        self.align_note: Optional[str] = None
        #: why the last change to linked gels wasn't made, shown under the link switch and in Rotate
        self.link_note: Optional[str] = None
        #: the gel picked in the "Same scan as" menu while the switch is off, by the chosen gel's image (view state)
        self.same_scan_pick: dict = {}
        #: set by the window: ends the editing of a text field, so what was typed is taken now
        self.end_editing: Optional[Callable[[], None]] = None
        self.give_up_drag: Optional[Callable[[], object]] = None   # the canvas's: puts back what a drag still held has changed
        self.folder = Path(folder) if folder else None
        self.undo = _Steps(self)
        self._gesture_start: Optional[GelProject] = None
        self._gesture_name: Optional[str] = None   # the step's name, for a gesture another command closes
        self.tool = "lanes"
        #: whether the canvas shows one gel on its own (the switcher's Gel N) instead of the figure; view state, not saved
        self._shows_gel = False
        #: why the last tool change didn't happen, for the status line
        self.tool_note: Optional[str] = None
        #: what the last Find Bands did, shown under its button
        self.ladder_find_note: Optional[str] = None
        self._angle_guess: Optional[AngleGuess] = None
        #: what Find Lanes did, shown under its button
        self.lane_find_note: Optional[str] = None
        self._note_states: dict = {}   # what each note was said of, so it goes when that changes (see _drop_old_notes)
        self._width_asked = None   # the figure width last asked for that couldn't be had: (mm, the page's size)
        #: the chosen gel's crop when the Crop tool began, for Esc to put back (see remember_crop)
        self._crop_backup: Optional[tuple] = None
        self._single = None   # the gel with the lanes as a figure of its own (shown_stack, shown_layout), until the next change
        self.inspector_tab = "labels"
        self.inspector_visible = True
        self.show_guides = True
        self.snapping = True
        self._init_measure()
        self.selection = None            # ("text", Role) | ("divider", i) | ("tick", i) | ("name", i)
        self.placing_unit = False
        self.recent_names: list[str] = list(self.settings.value("recentNames", [], type=list))
        self.last_error: Optional[str] = None
        self.quick_labels = ql.shorthand(self.project)
        self.typing_quick = False
        self._quick_pause = QTimer(self)
        self._quick_pause.setSingleShot(True)
        self._quick_pause.setInterval(1000)
        self._quick_pause.timeout.connect(lambda: self.finish_quick_labels(normalize=False))
        # caches
        self.source: Optional[SourceImage] = None
        self.working: Optional[WorkingImage] = None
        self.dark = None
        self.view_full: Optional[QImage] = None
        self.view_array = None
        self.layout: Optional[FigureLayout] = None
        self.stack: Optional[stacked.StackGeometry] = None
        self.image_w = self.image_h = 0
        self._image_key = self._view_key = self._stats_key = None
        self._stats = None
        self._channel_stats_key = self._channel_stats = None   # the same for the chosen channel of a colour gel
        self._strip_cache: dict = {}       # by image name: key, source, working, dark, view key, view array, view image
        self._strip_failures: dict = {}    # image name → the settings it failed to decode with, reported once
        #: each stacked gel's working-image size, index-aligned with project.strips; None for a gel that can't be read
        self.strip_sizes: list[Optional[tuple[int, int]]] = []
        #: why the gel with the lanes can't be shown ("Gel 1's image (file) can't be read."), None when it can
        self.main_problem: Optional[str] = None
        self._main_failed = None           # the settings the main image failed to decode with, reported once
        self._digests: dict = {}           # id(image bytes) → (the bytes, their SHA-256), so a panel refresh doesn't hash
        self._seen: dict = {}              # image file name → its bytes, for every image this project has had this session
        self._composed = (None, None)
        # a gel's angle while it is being changed (see live_rotation): its exact pixels wait, and the picture built at the
        # last exact angle is shown turned by the difference. The angles the pixels were built at, and small copies of
        # the pictures to turn (quick to draw).
        self._lazy = False
        self._built_rot = 0.0
        self._small: dict = {}
        self._settle_timer = QTimer(self)
        self._settle_timer.setSingleShot(True)
        self._settle_timer.setInterval(250)
        self._settle_timer.timeout.connect(self.build_exact)
        self._job: Optional[_Job] = None   # the background build of the exact pixels, while one runs
        self._keep_lazy = False
        self._built.connect(self._land)
        self._sibling_read.connect(self._sibling_landed)
        self.refresh_caches()
        if package is not None:   # a loaded project: rows and marks that don't fit their gels (a damaged file) are put right
            before = self.project.copy()
            self.project.normalize((self.image_w, self.image_h) if self.working is not None else None, self.strip_sizes)
            if self.project != before:
                self.refresh_caches()
        self._note_images()
        self._start_thumbnails()

    # ------------------------------------------------------------------------------------------------ document

    @property
    def has_image(self) -> bool:
        return self.image_data is not None

    @property
    def title(self) -> str:
        return self.folder.name if self.folder else "Untitled"

    @property
    def dirty(self) -> bool:
        return not self.undo.isClean() or (self.has_image and self.folder is None)

    def package(self) -> GelPackage:
        """The chosen figure as a package of its own, a copy to work on."""
        pkg = self.figures.package(self._current + 1)
        pkg.project = pkg.project.copy()
        return pkg

    def save_to(self, folder: Path) -> None:
        """Writes the project to a .gelscribe folder. Raises ProjectError (or OSError), having written nothing, when it
        can't be saved there."""
        self.finish_open_edits()
        self._note_images()
        self.figures.write(folder)
        self._drop_removed_copies(Path(folder))
        self.folder = Path(folder)
        self.undo.setClean()
        self.view_changed.emit()

    def _note_images(self) -> None:
        """Remembers every image the project has had this session, by file name, for _drop_removed_copies."""
        if self.has_image:
            self._seen.update(self.figures.images)

    def _drop_removed_copies(self, folder: Path) -> None:
        """The copy in a .gelscribe package of a gel that was taken out goes at the next save, unless a gel is stored under
        that name (ignoring case) or the file isn't that very image. The original it came from is never touched, and in a
        plain folder (a project.json that isn't inside a .gelscribe package) no image is ever deleted: they're the user's."""
        if not is_gelscribe_folder(folder):
            return
        used = {name_key(n) for n in self.figures.used_image_names}
        for name, data in list(self._seen.items()):
            if name_key(name) in used or not is_plain_name(name):
                continue
            try:
                if (folder / name).is_file() and (folder / name).read_bytes() == data:
                    (folder / name).unlink()
            except OSError:
                continue   # left where it is
            del self._seen[name]

    def dispose(self) -> None:
        """Its window is closing: nothing more reaches it (a dirty undo stack still signals as it's destroyed)."""
        self._quick_pause.stop()
        self._settle_timer.stop()
        self._thumb_timer.stop()
        self._drop_job()
        self.end_editing = self.give_up_drag = None
        self.undo.blockSignals(True)
        self.blockSignals(True)

    def adopt_image(self, path: Path) -> None:
        """Starts the project around an image (the drop zone, Choose Image). Undoable, back to the empty window."""
        self.adopt_package(new_scans.new_package(path, self.settings))
        self.choose_tab("figure")   # the image first, then what goes on it
        self.look_for_second_channel(path)   # a LI-COR scan's other channel, offered once (only while it is the one gel)
        self.say(self.opening_note([(Path(path).name, self.image_data)]))

    def adopt_package(self, pkg: GelPackage, name: str = "Choose Image", as_new: bool = True) -> None:
        """Makes the chosen (empty) figure pkg, one undo step. as_new False: a figure that was made before, left as it is."""
        self._replace_figure(new_scans.adjusted(pkg, 0, self.settings) if as_new else pkg, name)
        self.quick_labels = ql.shorthand(self.project)
        self.view_changed.emit()

    def start_from_example(self) -> None:
        """An empty window's project becomes a copy of the example, as it is: none of the settings for new gels apply to it."""
        self.adopt_package(example.package(), "Open Example", as_new=False)
        self.choose_tab("figure")
        self.zoom_request.emit("fit")
        self.say_done(example.NOTE)

    @staticmethod
    def opening_note(files: list) -> Optional[str]:
        """What there is to know about image files just opened or added, (name, bytes) each (the orientation tag was followed, only the
        first page was read), with the file's name when there are several; None when nothing."""
        out = []
        for name, data in files:
            notes = opening_notes(data) if data else []
            if notes:
                out.append((f"{name}: " if len(files) > 1 else "") + " ".join(notes))
        return "\n".join(out) or None

    def say_what_opened(self) -> None:
        """A new project's window has opened: what there is to know about its image, and the band names that came from another gel (New
        Gel with These Labels; a project just made from an image has no others)."""
        lines = [self.opening_note([(self.project.image, self.image_data)]) if self.has_image else None,
                 edit_notes.carried_note(len(self.project.annotations))]
        self.say("\n".join(x for x in lines if x) or None)

    def say(self, text: Optional[str], seconds: float = 12, files: tuple = ()) -> None:
        """Says in the status pill what came of a command: long enough to read a sentence or two. None says nothing."""
        if text:
            self.said.emit(text, float(seconds), [str(f) for f in files])

    def say_done(self, text: str, files: tuple = ()) -> None:
        """What a command just did ("Copied figure"), and the files it made, which the pill offers to show in their folder."""
        self.say(text, 8 if files else 4, files)

    # ------------------------------------------------------------------------------------------------ edits

    def _changed(self) -> None:
        self.refresh_caches()
        if not self.project.strips:
            self._shows_gel = False   # one gel left: no switcher, no gel view (and it doesn't come back with the gel)
        self._drop_old_notes()
        self._thumb_timer.start()
        self.changed.emit()

    def edit(self, name: str, fn: Callable[[GelProject], None]) -> None:
        """One undo step; nothing is registered if fn made no difference. The change then goes to the gels linked with the one it
        changed (links.following_links), in the same step. One that linked gels can't follow (a rotation while one keeps its original
        pixels) changes nothing, and link_note says why."""
        self.close_gesture()   # close the typing run or drag first: clean undo
        self._lazy = False   # (an edit that is not the live dragging of an angle gets its exact pixels now)
        self._drop_job()
        after = self.project.copy()
        fn(after)
        self._follow_links(after, self.project, self.active_strip)
        if after == self.project:
            return
        self._push(name, after)

    def live(self, fn: Callable[[GelProject], None]) -> None:
        """Live, unrecorded update during a drag; end_gesture makes it one undo step. Linked gels follow, as in edit."""
        if self._gesture_start is None:
            self._gesture_start = self.project
            self.project = self.project.copy()
        before = self.project.copy() if links.has_links(self.project) else None
        fn(self.project)
        if before is not None or links.has_links(self.project):
            self._follow_links(self.project, before or self._gesture_start, self.active_strip)
        self._changed()

    def end_gesture(self, name: str) -> None:
        start, self._gesture_start, self._gesture_name = self._gesture_start, None, None
        if start is None:
            return
        end, self.project = self.project, start
        if start == end:
            self.refresh_caches()
            return
        self._push(name, end)

    def cancel_gesture(self) -> None:
        """Gives up a drag that is still going: the project is again what it was when the drag began. No undo step."""
        start, self._gesture_start, self._gesture_name = self._gesture_start, None, None
        if start is not None:
            self.project = start
            self._lazy = False
            self._changed()

    def close_gesture(self) -> None:
        """A typing run in Quick labels, or a drag, that is still going becomes a step of its own."""
        if self.typing_quick:
            self.finish_quick_labels(normalize=False)
        if self._gesture_start is not None:
            self.end_gesture(self._gesture_name or "Edit")

    def finish_open_edits(self) -> None:
        """What every command on figures, Save, Undo and Redo do first: a field being typed in is finished, and a typing run or a drag
        that is still going is closed as a step of its own, all on the figure they belong to."""
        if self.end_editing is not None:
            self.end_editing()
        self.close_gesture()

    def _file_size(self, p: GelProject):
        """Each gel's size as stored in its file, by its number in p (None = the gel with the lanes), from the decoded images."""
        def size(g: Optional[int]) -> Optional[tuple]:
            if g is None:
                src = self.source
            else:
                c = self._strip_cache.get(self._cache_key(p.strips[g - 1])) if 1 <= g <= len(p.strips) else None
                src = c["source"] if c is not None else None
            return None if src is None else (src.width, src.height)
        return size

    def _follow_links(self, p: GelProject, before: GelProject, acting: Optional[int]) -> None:
        """p (the project as an edit left it) with the linked gels made like the one that changed since before; back to before when
        they can't follow."""
        if not links.has_links(p):
            return
        try:
            links.adopt(p, links.following_links(p, before, acting, self._file_size(p)))
        except links.LinkError as e:
            links.adopt(p, before.copy())
            self.link_note = str(e)
            self._note_states["link"] = self._link_state(before)

    # ------------------------------------------------------------------------------------------------ notes about what a command did

    def clear_notes(self) -> None:
        """Every note goes: another figure or gel is chosen, or a step was undone or redone."""
        self.align_note = self.link_note = self.measure_note = None
        self.lane_find_note = self.ladder_find_note = self.last_error = self._angle_guess = None
        self._width_asked = None

    @staticmethod
    def _link_state(p: GelProject) -> tuple:
        gels = [None, *range(1, len(p.strips) + 1)]
        return tuple((p.is_strict(g), p.rotate_deg if g is None else p.strips[g - 1].rotate_deg) for g in gels)

    def _note_state(self, note: str):
        p = self.project
        if note == "lanes":
            return len(self.lane_set.centers), self._bands_dark_setting(self.lane_gel)
        if note == "ladder":
            return tuple(b.y for b in p.ladder.bands) if p.ladder else (), p.lane_count
        return self._link_state(p)

    def _say_note(self, note: str, text: Optional[str]) -> None:
        """Puts text under the button of "lanes" (Find Lanes) or "ladder" (Find Bands) until what it describes changes."""
        setattr(self, "lane_find_note" if note == "lanes" else "ladder_find_note", text)
        self._note_states[note] = self._note_state(note)

    def _drop_old_notes(self) -> None:
        """Drops the notes that no longer describe the figure: other lanes than Find Lanes counted, other ticks than Find Bands left, or
        a Keep original pixels switch or an angle changed since linked gels couldn't follow."""
        for note, name in (("lanes", "lane_find_note"), ("ladder", "ladder_find_note"), ("link", "link_note")):
            if getattr(self, name) is not None and self._note_states.get(note) != self._note_state(note):
                setattr(self, name, None)

    def _bands_dark_setting(self, gel: Optional[int]) -> bool:
        return (self.project.display if gel is None else self.project.strips[gel - 1].display).bands_dark

    # ------------------------------------------------------------------------------------------------ caches

    def refresh_caches(self) -> None:
        self._single = None
        if self.image_data is None:
            self.source = self.working = self.dark = self.view_full = self.view_array = self.layout = None
            self.stack = None
            self.image_w = self.image_h = 0
            self._image_key = self._view_key = None
            self.strip_sizes = []
            self.main_problem = None
            return
        p = self.project
        key = (id(self.image_data), p.strict, p.rotate_deg, p.fill_padding, p.fill_mode, p.fill_value,
               p.display.bands_dark, p.turn, p.flip)
        # only the angle changed while it is being dragged: the pixels for it are made when it stops (settle)
        only_angle = (self._lazy and self.working is not None and self._image_key is not None
                      and key[:2] + key[3:] == self._image_key[:2] + self._image_key[3:])
        if only_angle:
            key = self._image_key
        if key != self._image_key:
            if key == self._main_failed:   # told already: not tried again on every redraw
                return
            try:
                if self.source is None or self.source.data is not self.image_data:
                    self.source = SourceImage(self.image_data)
                self.working = WorkingImage(self.source, p)
                self.dark = self.working.darkness(p.display.bands_dark)
            except Exception as e:   # an unreadable image, or one that is too big (which says so)
                self._main_failed = key
                known = str(e) if isinstance(e, ImageError) and str(e) != UNREADABLE else None
                self.source = self.working = self.dark = self.view_full = self.view_array = self.layout = None
                self.stack = None
                self.image_w = self.image_h = 0
                self._image_key = self._view_key = None
                self.main_problem = known or stacked.unreadable_message(p, None)
                self.message.emit(self.main_problem)
                return
            self.main_problem = None
            self._main_failed = None
            self.image_w, self.image_h = self.working.width, self.working.height
            self._image_key, self._view_key = key, None
            self._built_rot = p.effective_rotation
        d = p.display
        vk = (key, p.view_enhance, display_key(d))
        if vk != self._view_key:
            self.view_array = self.working.view_image(p, p.view_enhance)
            self.view_full = render.qimage(self.view_array)
            self._view_key = vk
        self._refresh_strip_caches(p)
        self.stack = stacked.StackGeometry(p, self.image_w, self.image_h, self.strip_sizes)
        self.layout = make_layout(p, self.image_w, self.image_h, self.stack)

    # ------------------------------------------------------------------------------------------------ rotation preview

    def pending_rotation(self, strip: Optional[int] = None) -> float:
        """How far (degrees, counter-clockwise) a gel's angle is ahead of its built pixels: 0 when they are exact. While it is not
        0 the canvas draws the gel's picture turned by it."""
        p = self.project
        if strip is None:
            return p.effective_rotation - self._built_rot if self.working is not None else 0.0
        c = self._strip_cache.get(self._cache_key(p.strips[strip - 1])) if 1 <= strip <= len(p.strips) else None
        if c is None:
            return 0.0
        return (0.0 if p.is_strict(strip) else p.strips[strip - 1].rotate_deg) - c.get("rot", 0.0)

    def figure_fill(self, strip: Optional[int] = None) -> float:
        """The gray (0 to 1) the corners an angle uncovers are filled with, for a gel."""
        gel = self.working if strip is None else self.strip_working(strip)
        return gel.figure_fill if gel is not None else 1.0

    def preview_image(self, strip: Optional[int] = None) -> Optional[QImage]:
        """A gel's picture (as built, at its last exact angle) at a size that is quick to turn and draw, for the preview of an
        angle being changed; cached until the picture changes. The canvas draws it over the whole gel's frame."""
        full = self.view_full if strip is None else self._strip(strip, "qview")
        if full is None:
            return None
        key = (id(full), full.width(), full.height())
        hit = self._small.get(strip)
        if hit is None or hit[0] != key:
            long = max(full.width(), full.height())
            small = full if long <= PREVIEW_SIDE else full.scaled(
                max(1, round(full.width() * PREVIEW_SIDE / long)), max(1, round(full.height() * PREVIEW_SIDE / long)),
                Qt.AspectRatioMode.IgnoreAspectRatio, Qt.TransformationMode.SmoothTransformation)
            hit = self._small[strip] = (key, small)
        return hit[1]

    @property
    def rotation_pending(self) -> bool:
        return self.working is not None and (self.pending_rotation(None) != 0 or
                                             any(self.pending_rotation(k + 1) != 0 for k in range(len(self.project.strips))))

    def _drop_job(self) -> None:
        if self._job is not None:
            self._job.cancel.set()
            self._job = None

    def build_exact(self) -> None:
        """Starts making the exact pixels for the angles that are only being previewed, on another thread (a newer angle drops
        the job and the pixels it was making); the window stays alive and the preview stays up until they land."""
        self._settle_timer.stop()
        if not self.rotation_pending or self.source is None:
            return
        self._drop_job()
        p = self.project.copy()
        job = _Job(p)
        job.main = (self.source, self.pending_rotation(None) != 0)
        job.strips = []
        for k in range(1, len(p.strips) + 1):
            c = self._strip_cache.get(self._cache_key(p.strips[k - 1]))
            if c is not None and self.pending_rotation(k) != 0:
                job.strips.append((k, c))
        self._job = job
        QThreadPool.globalInstance().start(_Run(job, self._built))

    def _land(self, job: "_Job") -> None:
        """A background build finished (on the main thread): its pixels replace the previewed ones when they are still the ones
        wanted (the angles unchanged since)."""
        if job is not self._job:
            return
        self._job = None
        if job.error is not None or job.cancel.is_set():
            return
        p, q = self.project, job.project
        if job.main_out is not None:
            if p.effective_rotation != q.effective_rotation or self._image_key is None or self._image_key[0] != id(self.image_data):
                return
            working, dark, key, view = job.main_out
            self.working, self.dark = working, dark
            self._image_key, self._built_rot = key, q.effective_rotation
            d = q.display
            self.view_array, self.view_full = view, render.qimage(view)
            self._view_key = (key, q.view_enhance, display_key(d))
        for k, c in job.strip_out:
            if k > len(p.strips) or self._cache_key(p.strips[k - 1]) != c["gel"]:
                continue
            now = 0.0 if p.is_strict(k) else p.strips[k - 1].rotate_deg
            if now != c["rot"]:
                continue
            c["qview"] = render.qimage(c["view"])
            self._strip_cache[c["gel"]] = c
        self._lazy = False
        self.refresh_caches()
        self.changed.emit()

    def settle(self) -> None:
        """The exact pixels for any angle that is only being previewed, now: what exports, detection and everything that reads pixels
        want. A build in the background that is making them is waited for."""
        self._settle_timer.stop()
        self._lazy = False
        if not self.rotation_pending:
            return
        job = self._job
        if job is not None and job.done.wait(timeout=60) and job is self._job:
            self._land(job)
            if not self.rotation_pending:
                return
        self._drop_job()
        self.refresh_caches()
        self.changed.emit()

    def live_rotation(self, degrees: float) -> None:
        """Live, while the angle of the chosen gel is dragged (a slider) or stepped: the picture shows at once as the last exact one
        turned by the difference, and the exact pixels are made, on another thread, when the angle has held still for a moment
        (or end_rotation)."""
        d = min(max(degrees, -45), 45)
        k = self.active_strip
        size = self.gel_size(k)
        if size is None or self._refuses_linked_rotation(d):
            return
        w, h = size
        self._lazy = True
        self._drop_job()   # whatever was being made is for an older angle
        if k is not None:
            self.live(lambda p: ops.set_strip_rotation(p, k, d, w, h))
        else:
            self.live(lambda p: ops.set_rotation(p, d, self.image_w, self.image_h))
        self._settle_timer.start()

    def end_rotation(self) -> None:
        """The change of angle is over: one undo step, and the exact pixels are made (in the background)."""
        self._settle_timer.stop()
        self._lazy = True
        self._keep_lazy = True   # (the undo step's first redo must not ask for them on this thread)
        try:
            self.end_gesture("Rotate Gel" if self.active_strip is not None else "Rotate")
        finally:
            self._keep_lazy = False
        self.build_exact()

    # ------------------------------------------------------------------------------------------------ stacked gels

    @staticmethod
    def _cache_key(s) -> str:
        """What a stacked gel's cached pictures are kept under: the gel itself and its file. Removing one doesn't muddle the others,
        and two gels made from one file each keep their own turn, flip and brightness."""
        return s.uid + "|" + s.image

    def _refresh_strip_caches(self, p: GelProject) -> None:
        sizes: list[Optional[tuple[int, int]]] = []
        for i, s in enumerate(p.strips):
            data = self.strip_images.get(s.image)
            gel = self._cache_key(s)
            c = self._strip_cache.get(gel)
            if data is not None:
                key = (id(data), p.is_strict(i + 1), s.rotate_deg, s.turn, p.fill_padding, p.fill_mode, p.fill_value,
                       s.display.bands_dark, s.flip)
                if (self._lazy and c is not None and c["key"][:2] + c["key"][3:] == key[:2] + key[3:]):
                    key = c["key"]   # only its angle changed, while it is being dragged: see refresh_caches
                if c is None or c["key"] != key:
                    c = self._decode_strip(p, i + 1, data, key, c)
            else:
                c = None   # no picture stored for this gel
            if c is None:   # it can't be read: its place stays, empty, so no other gel's image moves into it
                self._strip_cache.pop(gel, None)
                sizes.append(None)
                continue
            d = s.display
            vk = (c["key"], display_key(d))
            if c["view_key"] != vk:
                c["view"] = c["working"].view_image(p.strip_project(i + 1))
                c["qview"] = render.qimage(c["view"])
                c["view_key"] = vk
            self._strip_cache[gel] = c
            sizes.append((c["working"].width, c["working"].height))
        names = {self._cache_key(s) for s in p.strips}
        self._strip_cache = {k: v for k, v in self._strip_cache.items() if k in names}
        self._strip_failures = {k: v for k, v in self._strip_failures.items() if k in names}
        self.strip_sizes = sizes

    def _decode_strip(self, p: GelProject, k: int, data: bytes, key: tuple, old: Optional[dict]) -> Optional[dict]:
        """Gel k's decoded images for these settings (the old ones' source is kept when only a setting changed), or None
        when it can't be read; that is said once."""
        s = p.strips[k - 1]
        if self._strip_failures.get(self._cache_key(s)) == key:
            return None
        try:
            source = old["source"] if old is not None and old["source"].data is data else SourceImage(data)
            w = WorkingImage(source, p.strip_project(k))
            return {"key": key, "source": source, "working": w, "dark": w.darkness(s.display.bands_dark),
                    "view_key": None, "view": None, "qview": None, "rot": 0.0 if p.is_strict(k) else s.rotate_deg}
        except Exception:   # an unreadable image
            self._strip_failures[self._cache_key(s)] = key
            self.message.emit(stacked.unreadable_message(p, k))
            return None

    @property
    def active_problem(self) -> Optional[str]:
        """Why the chosen gel's image can't be used, or None."""
        k = self.active_strip
        if k is None:
            return self.main_problem
        return stacked.unreadable_message(self.project, k) if k <= len(self.strip_sizes) and self.strip_sizes[k - 1] is None else None

    @property
    def unreadable_gel(self) -> Optional[str]:
        """Why the figure can't be made: "Gel N's image (file) can't be read." for the gel nearest the top whose image
        can't be read (N counted from the top), or None when every gel is there."""
        p = self.project
        bad: list[Optional[int]] = [k + 1 for k, size in enumerate(self.strip_sizes) if size is None]
        if self.main_problem:
            bad.append(None)
        if not bad:
            return None
        first = min(bad, key=p.position_of)
        return self.main_problem if first is None else stacked.unreadable_message(p, first)

    def _strip(self, k: Optional[int], what: str):
        if k is None or not 1 <= k <= len(self.project.strips):
            return None
        c = self._strip_cache.get(self._cache_key(self.project.strips[k - 1]))
        return c[what] if c else None

    def strip_working(self, k: int) -> Optional[WorkingImage]:
        return self._strip(k, "working")

    @property
    def strip_workings(self) -> list[Optional[WorkingImage]]:
        """Every stacked gel's working image by its number in strips, None for one that can't be read: no gel's picture
        takes another's place."""
        return [self.strip_working(k + 1) for k in range(len(self.project.strips))]

    def gel_size(self, strip: Optional[int]) -> Optional[tuple[int, int]]:
        """A gel's working-image size (None = the gel with the lanes); None while it can't be read."""
        if strip is None:
            return (self.image_w, self.image_h) if self.working is not None else None
        return self.strip_sizes[strip - 1] if 1 <= strip <= len(self.strip_sizes) else None

    def gel_name(self, strip: Optional[int]) -> str:
        """A gel's name: its place in the stack, counted from the top (None = the gel with the lanes)."""
        return f"Gel {self.project.position_of(strip) + 1}"

    @property
    def active_strip(self) -> Optional[int]:
        """The gel the Figure tab, crop and straighten work on: None = the one with the lanes, else its number in
        project.strips."""
        uid = self._active_uid
        return None if uid is None else next((i + 1 for i, s in enumerate(self.project.strips) if s.uid == uid), None)

    @active_strip.setter
    def active_strip(self, k: Optional[int]) -> None:
        # remembered by the gel's own id, so it stays the same gel when gels change places, by undo and redo too
        if k != self.active_strip:
            self.channel_choice = None   # another gel: its picker starts on its own first channel range
            self.clear_notes()
            self._single = None
        self.link_note = None
        self._active_uid = self.project.strips[k - 1].uid if k is not None and 1 <= k <= len(self.project.strips) else None

    def choose_gel(self, k: Optional[int]) -> None:
        """Makes gel k (None = the gel with the lanes) the chosen one. With a gel view showing, the view moves to it (and
        zooms to fit); on the figure it only chooses."""
        if k != self.active_strip:
            self._take_typing()   # a number typed for the last gel stays with it
            self.active_strip = k
            self.align_note = None
            self.selection = None
            self.remember_crop()
            if self._shows_gel:
                self._gel_view_changed()
            self.view_changed.emit()

    def _take_typing(self) -> None:
        if self.end_editing is not None:
            self.end_editing()

    @property
    def shows_gel(self) -> bool:
        """Whether one gel is shown on its own: the switcher's Gel N rather than Figure (only with several gels)."""
        return self._shows_gel and bool(self.project.strips)

    @property
    def views_other_gel(self) -> bool:
        """Whether the gel on view is a stacked one (each gel on view is a small figure of its own, see shown_stack)."""
        return self.shows_gel and self.active_strip is not None

    @property
    def lanes_tool_off(self) -> bool:
        """The lane dividers belong to the gel with the lanes, so they can't be set while another gel is on view. Side by side
        every gel has its own lanes, set right in the figure (a click on a gel chooses it) or in its own view."""
        return not self.project.is_side_by_side and self.views_other_gel

    @property
    def lanes_tool_note(self) -> str:
        return f"Lane dividers are set on {self.gel_name(None)}, the gel with the lanes."

    @property
    def lane_gel(self) -> Optional[int]:
        """The gel whose lane dividers the Lane tool edits: side by side, the chosen gel (the one on view, or the one last clicked
        in the figure); else the gel with the lanes (None)."""
        return self.active_strip if self.project.is_side_by_side else None

    @property
    def lane_set(self):
        """Its dividers and lanes."""
        return self.project.lanes_of(self.lane_gel)

    @property
    def lane_gel_size(self) -> tuple[int, int]:
        return self.gel_size(self.lane_gel) or (self.image_w, self.image_h)

    @property
    def lane_rows(self) -> tuple[float, float]:
        """The rows of that gel the figure keeps (where the divider ends are)."""
        k = self.lane_gel
        if k is not None and 1 <= k <= len(self.project.strips):
            return self.project.strips[k - 1].used_rows(self.lane_gel_size[1])
        c = self.crop
        return c.y0, c.y1

    def show_gel(self, k: Optional[int]) -> None:
        """The switcher's Gel N: gel k (None = the gel with the lanes) is chosen and shown on its own, zoomed to fit."""
        if not self.project.strips or (k is not None and not 1 <= k <= len(self.project.strips)):
            return
        if k != self.active_strip:
            self._take_typing()
            self.active_strip = k
            self.align_note = None
        self._shows_gel = True
        self._single = None
        self.selection = None
        self.remember_crop()
        self._gel_view_changed()
        self.view_changed.emit()

    def show_figure(self) -> None:
        """The switcher's Figure: the stacked figure again, zoomed to fit. The chosen gel stays chosen."""
        self._shows_gel = False
        if self.lanes_tool_off and self.tool == "lanes":   # side by side the figure has no dividers to set
            self.tool = "select"
        self.selection = None
        self.zoom_request.emit("fit")
        self.view_changed.emit()

    def _gel_view_changed(self) -> None:
        """A gel view opened or moved to another gel: the lane divider tool is only for the gel with the lanes, and the
        view fits."""
        if self.lanes_tool_off and self.tool == "lanes":
            self.tool = "select"
        self.selection = None
        self.zoom_request.emit("fit")

    @property
    def shown_stack(self) -> Optional[stacked.StackGeometry]:
        """The stack the canvas draws the figure from: the whole figure's, or (a gel view) the chosen gel's alone, as if it were the
        only gel (StackGeometry.alone). A stacked gel keeps the figure pixels it has in the whole figure, so its marks, snapping and
        drags are worked out as there."""
        if not self.shows_gel or self.working is None:
            return self.stack
        return self._alone()[0]

    @property
    def shown_layout(self) -> Optional[FigureLayout]:
        if not self.shows_gel or self.working is None:
            return self.layout
        return self._alone()[1]

    def _alone(self):
        if self._single is None:
            stack = stacked.StackGeometry.alone(self.active_strip, self.project, self.image_w, self.image_h, self.strip_sizes)
            if stack is None:   # that gel can't be read: the figure is all there is
                return self.stack, self.layout
            self._single = (stack, make_layout(self.project, self.image_w, self.image_h, stack))
        return self._single

    @property
    def active_name(self) -> str:
        return "Image" if not self.project.strips else self.gel_name(self.active_strip)

    @property
    def active_working(self) -> Optional[WorkingImage]:
        return self.working if self.active_strip is None else self.strip_working(self.active_strip)

    @property
    def active_view(self) -> Optional[QImage]:
        return self.view_full if self.active_strip is None else self._strip(self.active_strip, "qview")

    @property
    def active_size(self) -> tuple[int, int]:
        """The chosen gel's working-image size; 0 × 0 while that gel can't be read."""
        return self.gel_size(self.active_strip) or (0, 0)

    @property
    def active_display(self) -> DisplaySettings:
        k = self.active_strip
        return self.project.display if k is None else self.project.strips[k - 1].display

    @property
    def active_strict(self) -> bool:
        """Whether the chosen gel keeps its original pixels."""
        return self.project.is_strict(self.active_strip)

    @property
    def active_rotation(self) -> float:
        k = self.active_strip
        return self.project.rotate_deg if k is None else self.project.strips[k - 1].rotate_deg

    @property
    def active_strip_rect(self) -> Optional[PixelRect]:
        """The chosen stacked gel's kept columns and rows in its own pixels: its own where it has set them, else the columns
        under the lanes gel's crop through the alignment."""
        k = self.active_strip
        size = self.gel_size(k) if k is not None else None
        if k is None or size is None or self.working is None:
            return None
        left, right = self.project.kept_columns(k, size[0], self.image_w, self.image_h)
        top, bottom = self.project.strips[k - 1].used_rows(size[1])
        return PixelRect(left, top, right, bottom)

    def figure_y(self, strip: Optional[int], y: float) -> Optional[float]:
        g = self.shown_stack
        return g.figure_y(strip, y, inside=False) if g else (y if strip is None else None)

    def clamp_mark_y(self, y: float, strip: Optional[int] = None) -> float:
        """Row y of gel strip (None = the one with the lanes) moved into the rows that gel shows in the figure: a tick or
        name belongs between them."""
        size = self.gel_size(strip)
        return y if size is None else self.project.clamp_y(y, strip, *size)

    def _snapped_in(self, q, x: float, fy: float, free: bool) -> float:
        """Row fy of the figure in a gel's own pixels, kept inside the rows that gel shows, snapped to a band there."""
        lx, ly = q.to_piece(x, min(max(fy, q.top), q.bottom - 1))
        d = self._strip(q.strip, "dark")
        y = float(sround(ly))
        if self.snapping and not free and d is not None:
            side = self.project.is_side_by_side
            base = self.project.lanes_of(q.strip).width if side else self.project.lanes.width
            w = (base if base > 0 else 100) * (1.0 if side else q.scale)
            s = snap_band(d, lx, ly, w, rows=(q.source_top, q.source_bottom))
            y = s if s is not None else y
        return self.project.clamp_y(y, q.strip, q.width, q.height)

    def snap_in_figure(self, x: float, y: float, free: bool) -> tuple[Optional[int], float, float]:
        """Snapping in whichever gel holds figure point (x, y): that gel, y in its own pixels, and y in the figure."""
        g = self.shown_stack
        if g is not None and g.side_by_side:   # side by side: the gel under the click, any gel
            q = g.piece_at_figure_x(x, y)
            if q is not None:
                ly = self._snapped_in(q, x, y, free)
                return q.strip, ly, q.to_figure(0, ly)[1]
        # (a gel on view by itself: only that gel can take the mark)
        q = g.piece_at_figure_y(y) if (g and (g.has_strips or g.pieces[0].strip is not None)) else None
        if q is None or q.strip is None:
            sy = self.snapped_y(x, y, free)
            return None, sy, sy
        ly = self._snapped_in(q, x, y, free)
        return q.strip, ly, q.to_figure(0, ly)[1]

    def snap_in_gel(self, strip: Optional[int], x: float, y: float, free: bool) -> float:
        """Row y of gel strip (None = the gel with the lanes) in its own pixels, kept inside the rows it shows in the figure and
        snapped to the centre of a band at column x of that gel, unless snapping is off or free."""
        y = self.clamp_mark_y(float(sround(y)), strip)
        d = self.dark if strip is None else self._strip(strip, "dark")
        if self.snapping and not free and d is not None:
            side = self.project.is_side_by_side
            base = self.project.lanes_of(strip).width if side else self.project.lanes.width
            lane_w = base if base > 0 else 100
            if strip is not None and not side:
                lane_w *= self.project.effective_alignment(strip)[1]
            s = snap_band(d, x, y, lane_w, rows=self.project.figure_rows(strip, d.shape[1], d.shape[0]))
            y = s if s is not None else y
        return self.clamp_mark_y(y, strip)

    def _lane_x(self, lane: int, q: stacked.Piece, fy: float) -> Optional[float]:
        """The figure column of lane's middle at figure row fy, on the gel q shows: a leaning lane isn't where it is at the top."""
        line = ops.lane_line(self.project, q.strip, lane, q.width, q.height)
        if line is None:
            return None
        y = q.to_piece(0, fy)[1]
        return q.to_figure(line.x_at(y), y)[0]

    def gel_layers(self) -> list[tuple[stacked.Piece, Optional[QImage]]]:
        """The gels in the figure, top to bottom, each with its cached picture (the whole frame, brightness & contrast
        applied; None for one that can't be read). The canvas paints the figure from these, so moving a gel or changing
        its contrast never composes the stack again."""
        g = self.shown_stack
        if g is None or self.view_full is None:
            return []
        return [(q, self.view_full if q.strip is None else self._strip(q.strip, "qview")) for q in g.pieces]

    @property
    def line_rgb(self) -> tuple[int, int, int]:
        """The line between gels as the exports have it: its own color when any gel is in color or none keeps its original pixels (the
        figure is made anew then, in color if the line needs it), else its gray level."""
        views = [self.view_array] + [self._strip(k + 1, "view") for k in range(len(self.project.strips))]
        if self.pixels_kept == "none" or any(v is not None and v.ndim == 3 for v in views):
            return separator_rgb(self.project.separator)
        g = separator_gray(self.project.separator)
        return g, g, g

    def display_cropped(self) -> Optional[QImage]:
        """The figure's gel composed into one picture, exactly as the stack lays it out (the canvas paints gel_layers
        instead, which is much quicker to change)."""
        if self.view_full is None:
            return None
        g = self.stack
        if g is None or not g.has_strips:
            r = self.crop
            return self.view_full.copy(int(r.x0), int(r.y0), int(r.width), int(r.height))
        key = (self._view_key, tuple(self._strip(k + 1, "view_key") for k in range(len(self.project.strips))),
               tuple(astuple(q) for q in g.pieces), tuple(g.crop.to_json()), g.separator_colour)
        if self._composed[0] != key:
            views = [self.view_array] + [self._strip(k + 1, "view") for k in range(len(self.project.strips))]
            img = stacked.view_image(views, g)
            self._composed = (key, render.qimage(img) if img is not None else None)
        return self._composed[1]

    def add_gel(self, data: bytes, name: str) -> int:
        """Adds a gel at the bottom of the stack, chooses it, and lines it up under the lanes if there are any yet. Its
        image goes in under a name no other image in the project (or its folder) has. Raises ImageError for a file that
        isn't an image GelScribe can read, such as a 32-bit floating-point one."""
        pkg = self.package()
        k = pkg.add_strip(data, name, names_in(self.folder) if self.folder else (), invert_raw=new_scans.inverts(self.settings))
        self.finish_open_edits()   # (what was typed is a step of its own)
        self.undo.beginMacro("Add Gel")   # with its lining up: one undo takes the gel away again
        try:
            self._replace_figure(new_scans.adjusted(pkg, len(self.project.strips) + 1, self.settings), "Add Gel")
            self._note_images()
            self.active_strip = k
            self.inspector_tab = "figure"
            self.inspector_visible = True
            if links.group_of(self.project, k) is not None:
                self.align_note = None   # the other channel of a scan already here: the link lines it up, pixel for pixel
            elif self.project.is_side_by_side or len(self.project.lanes.centers) >= 2:
                self.auto_align()
            else:
                self.align_note = f"Place the lane dividers on {self.gel_name(None)}, then Auto-align lines this gel up."
        finally:
            self.undo.endMacro()
        self.view_changed.emit()
        return k

    def add_gels(self, paths: list[Path]) -> list[str]:
        """Adds each image as a gel at the bottom, in order. A file that can't be added is left out, and said so in the
        list this returns (one text for each)."""
        failed, added = [], []
        for path in paths:
            try:
                data = Path(path).read_bytes()
                self.add_gel(data, Path(path).name)
                added.append((Path(path).name, data))
            except Exception as e:   # unreadable, not an image, or one GelScribe doesn't support
                failed.append(f"{Path(path).name} could not be added.\n\n{e}")
        self.say(self.opening_note(added))
        return failed

    # ------------------------------------------------------------------------------------------------ overlays

    display_key = staticmethod(display_key)   # as the Mac names it

    def tell_problem(self, title: str, message: str) -> None:
        """An alert for something that couldn't be done: kept in `problem`, and shown by the window."""
        self.problem = (title, message)
        self.problem_raised.emit(title, message)

    @property
    def gray_gels(self) -> list[OverlayCandidate]:
        """Every gray gel that can be read, in stack order."""
        p = self.project
        out = []
        for n, k in enumerate(p.stack_order):
            w = self.working if k is None else self.strip_working(k)
            if w is None or w.source.channels == 3:
                continue
            # the working source is turned as shown; the core compares the files as stored
            turn = p.turn if k is None else p.strips[k - 1].turn
            odd = turn % 2 == 1
            out.append(OverlayCandidate(n, k, p.image if k is None else p.strips[k - 1].image,
                                        w.source.height if odd else w.source.width, w.source.width if odd else w.source.height))
        return out

    @property
    def overlay_candidates(self) -> list[OverlayCandidate]:
        """The gray gels with another gray gel of the same size: what the Red and Green pickers list."""
        every = self.gray_gels
        return [a for a in every if any(b.place != a.place and (b.width, b.height) == (a.width, a.height) for b in every)]

    @property
    def can_add_overlay(self) -> bool:
        return bool(self.overlay_candidates)

    @staticmethod
    def overlay_defaults(c: list[OverlayCandidate]) -> Optional[tuple[int, int]]:
        """Where the pickers start (indexes into c): red is the gel whose file name has 700 or 680 in it, else the first; green
        the one of the same size with 800, else the next one of that size (from the top again after the last)."""
        def stem(i: int) -> str:
            return Path(c[i].image).stem
        if len(c) < 2:
            return None
        red = next((i for i in range(len(c)) if "700" in stem(i) or "680" in stem(i)), 0)
        same = [i for i in range(len(c)) if i != red and (c[i].width, c[i].height) == (c[red].width, c[red].height)]
        for pick in ([i for i in same if "800" in stem(i)], [i for i in same if i > red], same):
            if pick:
                return red, pick[0]
        return None

    def default_overlay_choice(self) -> Optional[OverlayChoice]:
        """The pickers of File > Add Overlay... at their defaults (None when no overlay is possible)."""
        c = self.overlay_candidates
        d = self.overlay_defaults(c)
        return None if d is None else OverlayChoice(c[d[0]].place, c[d[1]].place)

    def overlay_problem(self, choice: OverlayChoice) -> Optional[str]:
        """Why the dialog's choice can't be made into an overlay, in one line; None when it can."""
        c = self.overlay_candidates
        r = next((x for x in c if x.place == choice.red), None)
        g = next((x for x in c if x.place == choice.green), None)
        if r is None or g is None:
            return "Choose two gray gels."
        if r.place == g.place:
            return "Red and green are the same gel."
        if (r.width, r.height) != (g.width, g.height):
            return (f"Gel {r.place + 1} is {r.width} \u00d7 {r.height} px and Gel {g.place + 1} is {g.width} \u00d7 {g.height} px. "
                    "They must be the same size.")
        return None

    def add_overlay_choice(self, choice: OverlayChoice) -> Optional[int]:
        """The dialog's Add: the overlay of the two gels at these places in the stack."""
        order = self.project.stack_order
        if not (0 <= choice.red < len(order) and 0 <= choice.green < len(order)):
            return None
        return self.add_overlay(order[choice.red], order[choice.green])

    def _show_new_gel(self, k: int) -> None:
        self.active_strip = k
        self.align_note = None
        self.inspector_tab = "figure"
        self.inspector_visible = True
        self.view_changed.emit()

    def add_overlay(self, red: Optional[int], green: Optional[int]) -> Optional[int]:
        """Makes the overlay of two gels (None = the gel with the lanes) and adds it at the bottom, one undo step, and chooses
        it. An overlay that can't be made is told in an alert, as Add Gel does."""
        pkg = self.package()
        try:
            k = pkg.add_overlay(red, green, names_in(self.folder) if self.folder else ())
        except Exception as e:   # the core says why (a colour gel, two sizes, an image that can't be read)
            self.tell_problem("Can't add the overlay", str(e))
            return None
        self._replace_figure(new_scans.adjusted(pkg, len(self.project.strips) + 1, self.settings), "Add Overlay")
        self._note_images()
        self._show_new_gel(k)
        self.say(overlay_note(self.project, k))
        return k

    # ------------------------------------------------------------------------------------------------ a LI-COR scan's second channel

    def look_for_second_channel(self, path: Path) -> None:
        """After a new project is made from path: when it is a LI-COR raw scan whose other channel lies next to it, or a LI-COR zip
        that holds both channels, and the other can be read (gray, the same size), offers to add it and the overlay. The other
        channel is read on a background thread, so opening the first one is never held up; whatever goes wrong (no such file, no
        permission, another size) means no offer, and nothing is said."""
        s, path = self.source, Path(path)
        if s is None or not s.counts_from_float or s.channels == 3 or not path.is_file():
            return
        if is_zip_file(path):   # the project is the zip's 700 channel; the 800 comes out of the same zip
            fetch, this_is_red = partial(_zip_sibling, path), True
        else:
            found = second_channel(path.name)
            if found is None:
                return
            fetch, this_is_red = partial(_disk_sibling, path.parent, found[0]), found[1]
        QThreadPool.globalInstance().start(_Sibling(fetch, (s.width, s.height), self.project.image, this_is_red, self._sibling_read))

    def _sibling_landed(self, result) -> None:
        image, offer = result
        # only while the project is still the one gel it was opened with
        if self.project.image == image and not self.project.strips:
            self.second_channel_offer = offer
            self.second_channel_offered.emit()

    def add_second_channel(self) -> Optional[int]:
        """Add Both: the other channel as gel 2, exactly under the first (one membrane, so there is nothing to line up), then the
        overlay of the two, 700 red and 800 green, which ends up chosen. One undo step, Add Overlay. With the overlay switched off in
        Settings only the channel is added, linked to the first as the same scan (Add Gel)."""
        o, self.second_channel_offer = self.second_channel_offer, None
        if o is None:
            return None
        pkg = self.package()
        taken = names_in(self.folder) if self.folder else ()
        try:
            k = pkg.add_strip(o.data, o.name, taken, invert_raw=new_scans.inverts(self.settings))
        except Exception as e:
            self.tell_problem("Can't add the gel", f"{o.name}: {e}")
            return None
        if not new_scans.adds_overlay(self.settings):
            self._replace_figure(new_scans.adjusted(pkg, 1, self.settings), "Add Gel")
            self._note_images()
            self._show_new_gel(k)
            return k
        try:
            ko = pkg.add_overlay(None if o.this_is_red else k, k if o.this_is_red else None, taken)
        except Exception as e:
            self.tell_problem("Can't add the overlay", str(e))
            return None
        self._replace_figure(new_scans.adjusted(pkg, 1, self.settings), "Add Overlay")
        self._note_images()
        self._show_new_gel(ko)
        return ko

    # ------------------------------------------------------------------------------------------------ linked gels

    def set_linked(self, on: bool, overlay: int) -> None:
        """The link switch of overlay gel: on makes the other two gels like the red one (the green one when the red one is gone) and
        keeps them so; off lets each go its own way again. One undo step."""
        p = self.project
        if not 1 <= overlay <= len(p.strips) or p.strips[overlay - 1].overlay is None or p.strips[overlay - 1].overlay.linked == on:
            return
        self.link_note = None
        self.edit("Link Gels" if on else "Unlink Gels", lambda q: setattr(q.strips[overlay - 1].overlay, "linked", on))
        self.view_changed.emit()

    def same_scan_candidates(self, gel: Optional[int]) -> list:
        """The gels gel (None = the gel with the lanes) can be linked with as the same scan: the other gray gels whose files have its
        pixel size, top to bottom."""
        every = self.gray_gels
        me = next((c for c in every if c.strip == gel), None)
        return [] if me is None else [c.strip for c in every if c.strip != gel and (c.width, c.height) == (me.width, me.height)]

    def set_same_scan(self, gel: Optional[int], other: Optional[tuple]) -> None:
        """The "Same scan as" switch of gel: (g,) links it with gel g as the same scan, None unlinks it (whichever of the two names the
        other). The gel with the lanes, else the higher one, is the reference: the other is made like it. One undo step. Refused when
        a gel keeps its original pixels and would have to rotate (link_note says why)."""
        self.link_note = None
        now = links.same_scan_linked(self.project, gel)
        if other is None and now is None or other is not None and (other == now or other[0] not in self.same_scan_candidates(gel)):
            return
        self.edit("Unlink Scans" if other is None else "Link Scans", lambda p: links.set_same_scan_names(p, gel, other))
        self.view_changed.emit()

    @staticmethod
    def _linked_with_lanes_gel(p: GelProject, k: int) -> bool:
        """Whether gel k is linked with the gel with the lanes, so the link lines it up with that, never Auto-align."""
        g = links.group_of(p, k)
        return g is not None and 0 in g.members

    def _say_link_problem(self, why: str) -> None:
        """Why linked gels can't do what was asked: under the link switch, in Rotate and in the status pill."""
        self.link_note = why
        self._note_states["link"] = self._link_state(self.project)
        self.say(why, 4)
        self.view_changed.emit()

    def _refuses_linked_rotation(self, degrees: float) -> bool:
        """Whether rotating the chosen gel to degrees is refused because it is linked with gels of which one keeps its original pixels."""
        why = links.rotation_problem(self.project, self.active_strip) if degrees != 0 else None
        if why is None:
            return False
        self._say_link_problem(why)
        return True

    # ------------------------------------------------------------------------------------------------

    def remove_active_gel(self) -> None:
        """Takes the chosen gel out, with its ticks and names; the gel that takes its place is chosen next."""
        k = self.active_strip
        if k is None:
            return
        place = self.project.position_of(k)
        pkg = self.package()
        pkg.remove_strip(k)   # drops its image too, unless another gel is stored under that name
        self._replace_figure(pkg, "Remove Gel")
        self.selection = None
        order = self.project.stack_order
        self.active_strip = order[min(place, len(order) - 1)]
        self.align_note = None
        self.view_changed.emit()

    def set_separator(self, colour: str) -> None:
        """The line between gels: "black", "white" or a color like "#ff3300" (undoable; the same color again changes
        nothing, so registers nothing)."""
        c = parse_separator(colour)
        if c is not None:
            self.edit("Line Between Gels", lambda p: setattr(p, "separator", c))

    def set_separator_width(self, v: Optional[float]) -> None:
        """How thick the line between gels is, in points (0.25 to 10); None = as thick as the figure's lines again, following
        them. Not a number: nothing changes."""
        if v is not None:
            if not math.isfinite(v):
                return
            lo, hi = GelProject.SEPARATOR_WIDTHS
            v = min(max(v, lo), hi)
        self.edit("Line Between Gels Thickness", lambda p: setattr(p, "separator_width", v))

    def move_gel(self, src: int, dst: int) -> None:
        """Moves a gel from place src to place dst in the stack (from 0 at the top). The chosen gel stays chosen, and
        stays chosen through undo and redo."""
        self.edit("Move Gel", lambda p: ops.move_gel(p, src, dst))

    def _alignment(self, p: GelProject, k: int) -> Optional[tuple[stacked.AlignResult, Optional[str]]]:
        """Gel k lined up under the lanes of project p (as it is, or as an edit is about to make it), by that gel's own
        Keep original pixels setting: the fit, or why there is none, and a note when whole pixels fit it badly and
        stretching would do better. None when there are no lanes yet or the gel's image can't be read."""
        if p.is_side_by_side or not 1 <= k <= len(p.strips) or len(p.lanes.centers) < 2:
            return None
        c = self._strip_cache.get(self._cache_key(p.strips[k - 1]))
        if c is None:
            return None
        return stacked.align_gel(p, k, WorkingImage(c["source"], p.strip_project(k)))

    def _no_alignment(self, p: GelProject, k: int, r: Optional[stacked.AlignResult]) -> str:
        """What to tell the user when gel k could not be lined up (r: what _alignment gave)."""
        if len(p.lanes.centers) < 2:
            return f"Place the lane dividers on {self.gel_name(None)} first."
        if r is None:
            return stacked.unreadable_message(p, k)
        return r.message(p.position_of(k) + 1, p.is_strict(k)) or ""

    def _note(self, r: stacked.Alignment, keep: bool, hint: Optional[str] = None) -> str:
        lanes = f" ({r.worst / r.pitch * 100:.0f}% of a lane)" if r.pitch > 0 else ""
        tail = ("; keeping original pixels allows a shift only." if keep
                else (f"; stretched {(r.scale - 1) * 100:.2f}%." if r.scale != 1 else "."))
        return f"Lanes line up within {format_size(r.worst)} px{lanes}{tail}" + (f" {hint}" if hint else "")

    def _align_vertically(self, p: GelProject, k: int) -> Optional[str]:
        """Side by side, gel k lined up vertically with the gel with the lanes (the ladder bands both have, else the tops), in p.
        The note says which. None for a gel that can't be read."""
        size = self.gel_size(k)
        if size is None:
            return None
        c = p.effective_crop(self.image_w, self.image_h)
        return ops.align_vertically(p, k, (c.y0, c.y1), size[1])

    def set_arrangement(self, arrangement: str) -> None:
        """Stacks the gels top to bottom or puts them side by side (undoable). Each gel keeps its lanes, ticks, names and crop; the
        placement of each gel starts over, and going side by side lines them up by their ladder bands (or tops) straight away."""
        if arrangement == self.project.arrangement:
            return
        notes: list[str] = []

        def fn(p):
            ops.set_arrangement(p, arrangement)
            if arrangement == "side_by_side":   # gels arrive sized and lined up
                for k in range(1, len(p.strips) + 1):
                    n = self._align_vertically(p, k)
                    if n is not None:
                        notes.append(f"{self.gel_name(k)}: {n}")
        self.edit("Arrangement", fn)
        self.align_note = " ".join(notes) if notes else None
        if self.lanes_tool_off and self.tool == "lanes":
            self.tool = "select"
        self.refresh_caches()
        self.view_changed.emit()

    def auto_align(self) -> None:
        """Finds the chosen gel's lanes and lines them up under the lanes (a whole-pixel shift while that gel keeps its
        original pixels, a shift and a stretch when it doesn't). With no trustworthy fit it changes nothing and says why."""
        k = self.active_strip
        if k is None:
            return
        if self.project.is_side_by_side:   # vertical: the ladder bands both gels have, else the tops
            note: list = []
            self.edit("Auto-align Gel", lambda p: note.append(self._align_vertically(p, k)))
            self.align_note = note[0] if note else None
            self.view_changed.emit()
            return
        found = self._alignment(self.project, k)
        r, hint = found if found else (None, None)
        if r is None or r.alignment is None:
            self.align_note = self._no_alignment(self.project, k, r)
            self.view_changed.emit()
            return
        a = r.alignment

        self.edit("Auto-align Gel", lambda p: ops.align_strip(p, k, a.shift, a.scale))
        self.align_note = self._note(a, self.project.is_strict(k), hint)
        self.view_changed.emit()

    def auto_align_all(self) -> None:
        """Lines every stacked gel up under the lanes, in one step."""
        if self.project.is_side_by_side:
            notes: list[str] = []

            def vertical(p):
                for k in range(1, len(p.strips) + 1):
                    n = self._align_vertically(p, k)
                    if n is not None:
                        notes.append(f"{self.gel_name(k)}: {n}")
            self.edit("Auto-align Gels", vertical)
            self.align_note = " ".join(notes) if notes else None
            self.view_changed.emit()
            return
        if len(self.project.lanes.centers) < 2:
            self.align_note = f"Place the lane dividers on {self.gel_name(None)} first."
            self.view_changed.emit()
            return
        found, missed, hints = {}, [], []
        for k in range(1, len(self.project.strips) + 1):
            if self._linked_with_lanes_gel(self.project, k):
                continue   # lined up by the link
            r, hint = self._alignment(self.project, k) or (None, None)
            if r is not None and r.alignment is not None:
                found[k] = r.alignment
                if hint:
                    hints.append(hint)
            else:
                missed.append(self._no_alignment(self.project, k, r))
        if found:
            def fn(p):
                for k, a in found.items():
                    ops.align_strip(p, k, a.shift, a.scale)
            self.edit("Auto-align Gels", fn)
        worst = max((a.worst for a in found.values()), default=None)
        note = (f"Lined up {len(found)} gel{'' if len(found) == 1 else 's'}; the worst lane is {format_size(worst)} px off."
                if worst is not None else "")
        self.align_note = " ".join([note] + hints + missed).strip()
        self.view_changed.emit()

    def gel_shift(self, k: Optional[int]) -> float:
        """Where a gel sits sideways: the Shift field's number (k None = the gel with the lanes, in whole pixels)."""
        if k is None:
            return 0.0 if self.project.is_side_by_side else self.project.effective_main_shift
        return self.project.effective_alignment(k)[0]

    @property
    def active_shift(self) -> float:
        return self.gel_shift(self.active_strip)

    def set_shift(self, v: float) -> None:
        """The Shift field: the chosen gel's place sideways, the gel with the lanes' too."""
        k = self.active_strip
        if k is None and self.project.is_side_by_side:
            return   # the gel with the lanes is what the others are placed against
        self.edit("Line Up Gel", lambda p: ops.place_gel(p, k, v))

    def set_scale(self, v: float) -> None:
        k = self.active_strip
        if k is None or self.project.is_strict(k):
            return
        side = self.project.is_side_by_side
        lo, hi = SIDE_SCALES if side else (0.5, 2.0)
        new = min(max(sround(v * 10000) / 10000, lo), hi)
        size = self.gel_size(k)

        def fn(p):
            if side and size is not None:   # sized about the top of what the gel shows, which stays where it is
                shift, scale = p.effective_alignment(k)
                top = p.strips[k - 1].used_rows(size[1])[0]
                p.strips[k - 1].shift = top - new * ((top - shift) / scale)
            p.strips[k - 1].scale = new
        self.edit("Stretch Gel", fn)

    def strip_scale(self, k: Optional[int]) -> float:
        """A gel's stretch in the figure; 1 for the gel with the lanes (k None), which isn't stretched."""
        return 1.0 if k is None else self.project.effective_alignment(k)[1]

    def live_strip_shift(self, k: Optional[int], v: float) -> None:
        """Live, while a gel is dragged sideways (k None = the gel with the lanes)."""
        if k is None and self.project.is_side_by_side:
            return
        if k is None or 1 <= k <= len(self.project.strips):
            self.live(lambda p: ops.place_gel(p, k, v))

    def nudge_active_gel(self, dx: float) -> None:
        """Moves the chosen gel's picture dx figure pixels to the right (left when negative); the lanes gel takes its lane
        dividers, labels, ticks and names along, and no other gel moves."""
        k = self.active_strip
        sc = self.strip_scale(k)
        self.edit("Nudge Gel", lambda p: ops.place_gel(
            p, k, (p.effective_main_shift if k is None else p.strips[k - 1].shift) - sc * dx))

    def nudge_active_gel_rows(self, dy: float) -> None:
        """Moves the chosen gel's picture dy figure rows down (up when negative) against the gel with the lanes, side by side."""
        k = self.active_strip
        if k is None or not self.project.is_side_by_side:
            return
        sc = self.strip_scale(k)
        self.edit("Nudge Gel", lambda p: ops.place_gel(p, k, p.strips[k - 1].shift - sc * dy))

    def live_strip_rows(self, top: float, bottom: float) -> None:
        """Live, while only the chosen gel's rows are dragged: whole rows inside the gel, at least 8 of them. A drag that
        stays beyond one end of the gel has no rows to take, so the gel keeps the rows it had."""
        k = self.active_strip
        h = self.active_size[1]
        if k is None or h <= 0:
            return
        t, b = min(max(top, 0), h), min(max(bottom, 0), h)
        if not t < b:
            return
        self.live(lambda p: ops.set_strip_rows(p, k, float(sround(max(0, min(t, b - 8)))),
                                               float(sround(min(h, max(b, t + 8)))), h))

    def live_strip_crop(self, r: PixelRect) -> None:
        """Live, while the chosen gel's crop is dragged: whole pixels inside the gel, at least 8 of them each way. A drag that
        starts and stays beyond an edge of the gel has nothing to take, so the gel keeps the crop it had. Dragging only the rows
        leaves a gel that follows the lanes gel's crop following it."""
        k = self.active_strip
        size = self.gel_size(k) if k is not None else None
        if k is None or size is None or size[0] <= 0 or size[1] <= 0:
            return
        w, h = float(size[0]), float(size[1])
        l, rt = min(max(min(r.x0, r.x1), 0.0), w), min(max(max(r.x0, r.x1), 0.0), w)
        t, b = min(max(min(r.y0, r.y1), 0.0), h), min(max(max(r.y0, r.y1), 0.0), h)
        if not (l < rt and t < b):
            return
        now = self.active_strip_rect
        s = self.project.strips[k - 1]
        own = s.left is not None or s.right is not None
        left, right = float(sround(max(0.0, min(l, rt - 8)))), float(sround(min(w, max(rt, l + 8))))
        top, bottom = float(sround(max(0.0, min(t, b - 8)))), float(sround(min(h, max(b, t + 8))))

        def fn(p):
            ops.set_strip_crop(p, k, left, top, right, bottom, size[0], size[1])
            if not own and now is not None and left == now.x0 and right == now.x1:
                p.strips[k - 1].left = p.strips[k - 1].right = None
        self.live(fn)

    def _crop_now(self, uid: Optional[str]) -> Optional[tuple]:
        """A gel's crop, and what it is a crop of (its image, how it is turned): (gel, crop, picture)."""
        p = self.project
        if uid is None:
            c = p.crop
            return uid, None if c is None else (c.x0, c.y0, c.x1, c.y1), (p.image, p.turn, p.flip, p.rotate_deg)
        s = next((s for s in p.strips if s.uid == uid), None)
        return None if s is None else (uid, (s.left, s.right, s.top, s.bottom), (s.image, s.turn, s.flip, s.rotate_deg))

    def remember_crop(self) -> None:
        """The chosen gel's crop when the Crop tool began (or when the gel was chosen in it), for Esc to put back."""
        self._crop_backup = self._crop_now(self._active_uid) if self.tool == "crop" else None

    def cancel_crop(self) -> None:
        """Esc in the Crop tool: the gel's crop goes back to what it was when the tool began (one undo step), and the tool is left.
        Return leaves it with the crop as dragged. Once the gel is turned another way the old crop would be of other pixels."""
        b, self._crop_backup = self._crop_backup, None
        now = self._crop_now(b[0]) if b is not None else None
        if now is not None and now[2] == b[2] and now[1] != b[1]:
            def fn(p):
                if b[0] is None:
                    p.crop = None if b[1] is None else PixelRect(*b[1])
                    self._sync(p)
                    return
                s = next(s for s in p.strips if s.uid == b[0])
                s.left, s.right, s.top, s.bottom = b[1]
            self.edit("Cancel Crop", fn)
        self.set_tool("select")

    def turn_active(self, q: int) -> None:
        """Turns the chosen gel by quarter turns; a half turn keeps its marks, a quarter turn clears them. Its lanes
        now run the other way, so the gels it moves are lined up again in the same step."""
        k = self.active_strip
        self._change_active("Turn 180°" if q % 2 == 0 else "Turn 90°", lambda p, w, h: ops.turn(p, k, q, w, h))
        self.selection = None   # a quarter turn took the gel's ticks and names out; a half turn moved them

    def is_flipped(self, left_right: bool) -> bool:
        """Whether the chosen gel is mirrored left-right (left_right) or top-bottom."""
        k = self.active_strip
        lr, tb = flip_mirrors(self.project.strips[k - 1].flip if k is not None else self.project.flip)
        return lr if left_right else tb

    def flip_active(self, left_right: bool) -> None:
        """Mirrors the chosen gel as shown (a second time undoes it); its marks go with the image."""
        k = self.active_strip
        self._change_active("Flip Gel", lambda p, w, h: ops.flip(p, k, left_right, w, h))

    def _change_active(self, name: str, change: Callable[[GelProject, int, int], None]) -> None:
        """One undoable change to the chosen gel's pixels (change(project, width, height)), with the gels it moves
        lined up again in the same step."""
        k = self.active_strip
        size = self.gel_size(k)
        if size is None:   # a gel that can't be read has no picture to change
            return
        w, h = size
        changed = self.project.copy()
        change(changed, w, h)
        found, results = {}, {}
        for j in ([k] if k is not None else range(1, len(changed.strips) + 1)):
            if self._linked_with_lanes_gel(changed, j):
                continue   # it turns with the gel with the lanes and stays lined up with it
            got = self._alignment(changed, j)
            r = results[j] = got[0] if got else None
            if r is not None and r.alignment is not None:
                found[j] = r.alignment

        def fn(p):
            change(p, w, h)
            for j, a in found.items():
                ops.align_strip(p, j, a.shift, a.scale)
        self.edit(name, fn)
        if k in found:
            self.align_note = self._note(found[k], self.project.is_strict(k))
        else:
            self.align_note = (self._no_alignment(changed, k, results[k]) if k is not None and results.get(k) is not None
                               else None)
        self.view_changed.emit()

    @property
    def pixels_kept(self) -> str:
        """"all", "some" or "none" of the gels keep their original pixels."""
        keeps = stacked.keeps_original(self.project)
        return "all" if all(keeps) else "some" if any(keeps) else "none"

    @property
    def strict_problem_detail(self) -> Optional[tuple[int, str]]:
        """The gel (its number in strips) the gels that keep their pixels can't be stacked untouched because of, and the
        sentence about it ("Gel 2 is 8-bit RGB, the gel with the lanes 8-bit gray"), or None."""
        if self.working is None:
            return None
        return stacked.strict_problem_detail_for(self.working.source, [w.source if w is not None else None
                                                                       for w in self.strip_workings], self.gel_name,
                                                 stacked.keeps_original(self.project))

    @property
    def strict_problem(self) -> Optional[str]:
        """Why the gels that keep their original pixels can't be stacked untouched ("Gel 2 is 8-bit RGB, the gel with the
        lanes 8-bit gray"), or None."""
        if self.working is None:
            return None
        return stacked.strict_problem_for(self.working.source, [w.source if w is not None else None
                                                                for w in self.strip_workings], self.gel_name,
                                          stacked.keeps_original(self.project))

    @property
    def crop(self) -> PixelRect:
        return self.project.effective_crop(self.image_w, self.image_h)

    @property
    def geometry(self):
        w, h = self.lane_gel_size
        return ops.geometry(self.project, w, h, self.lane_gel)

    @property
    def measured_background(self) -> int:
        return int(sround(self.working.background * 255)) if self.working else 255

    def _sync(self, p: GelProject) -> None:
        w, h = self.lane_gel_size
        p.sync_lane_centers(w, h, self.lane_gel)

    # ------------------------------------------------------------------------------------------------ tools

    def set_tool(self, t: str) -> None:
        self.tool_note = None
        if t == "lanes" and self.lanes_tool_off:   # another gel's view: the dividers are the lanes gel's
            self.tool_note = self.lanes_tool_note
            self.message.emit(self.tool_note)
            t = "select"
        if t == self.tool:
            if self.tool_note:
                self.view_changed.emit()
            return
        if self.give_up_drag is not None:   # one still held is of the tool that goes
            self.give_up_drag()
        self.tool = t
        if self.selection and not self.tool_shows(self.selection):
            self.selection = None   # what can't be seen isn't left selected (Delete would take it)
        self.remember_crop()
        self.placing_unit = False
        if t in TOOL_TAB:   # the inspector follows: Ladder Ticks opens the Ladder tab, Crop the Figure tab, and so on
            self.inspector_tab = TOOL_TAB[t]
        if t in ("straighten", "measure"):
            self.inspector_visible = True   # straighten: the angle and Strict live there; measure: the numbers do
        self.view_changed.emit()
        if t in ("crop", "straighten"):   # their cards of the Figure tab, opened and scrolled to
            self.reveal.emit("crop" if t == "crop" else "rotate")

    def tool_shows(self, selection: tuple) -> bool:
        """Whether the canvas shows selection as selected with the tool that is chosen."""
        if self.tool in FULL_IMAGE_TOOLS:
            return False
        return {"box": self.tool == "measure", "tick": self.tool in ("ladder", "select"),
                "name": self.tool in ("names", "select")}.get(selection[0], True)

    def set_tab(self, t: str) -> None:
        self.inspector_tab = t
        self.view_changed.emit()

    def choose_tab(self, tab: str) -> None:
        """A click on an inspector tab: the tool follows, as the tab follows the tool. Figure and Export have no tool of
        their own, so they go to Select (a stray click can't add a tick), unless you're cropping, straightening or
        panning."""
        tool = {"labels": "lanes", "ladder": "ladder", "names": "names", "measure": "measure"}.get(tab)
        if tool is None and self.tool not in (("crop", "straighten", "pan") if tab == "figure" else ("pan",)):
            tool = "select"
        if tool:
            self.set_tool(tool)
        self.set_tab(tab)

    # ------------------------------------------------------------------------------------------------ lanes

    def add_divider(self, x: float, y: float) -> None:
        w, h = self.lane_gel_size
        gel = self.lane_gel
        self.edit("Add Lane Divider", lambda p: ops.add_divider(p, x, y, w, h, gel))

    def drag_divider(self, i: int, start: LaneDivider, kind: str, a: float, b: float = 0.0) -> None:
        """Live: kind "move" (dx=a, dot_y=b), "top" or "bottom" (x=a). Dragging one end keeps the other visible end
        (at the crop's top or bottom row) in place."""
        H = float(self.lane_gel_size[1])
        ya, yb = self.lane_rows
        gel = self.lane_gel

        def line(xa, y_a, xb, y_b):
            m = 0 if abs(y_b - y_a) < 1e-6 else (xb - xa) / (y_b - y_a)
            return xa - m * y_a, xa + m * (H - y_a)

        def fn(p):
            dividers = p.lanes_of(gel).dividers
            if i >= len(dividers):
                return
            d = LaneDivider(start.x_top, start.x_bottom, start.dot_y)
            if kind == "move":
                d.x_top += a
                d.x_bottom += a
                d.dot_y = b
            elif kind == "top":
                d.x_top, d.x_bottom = line(a, ya, start.x_at(yb, H), yb)
            else:
                d.x_top, d.x_bottom = line(start.x_at(ya, H), ya, a, yb)
            dividers[i] = d
            self._sync(p)
        self.live(fn)

    def end_divider_drag(self, i: Optional[int] = None, name: str = "Move Lane Divider") -> Optional[int]:
        """The drag of divider i is over: the dividers are put in order again, and it's one undo step. Returns where
        divider i is now (the order may have changed under it)."""
        dividers = self.lane_set.dividers
        moved = dividers[i] if i is not None and i < len(dividers) else None
        if self._gesture_start is not None:
            dividers.sort(key=lambda d: d.x_top + d.x_bottom)
            if moved is not None:
                i = next(j for j, d in enumerate(dividers) if d is moved)
            self._sync(self.project)
        self.end_gesture(name)
        return i

    def delete_divider(self, i: int) -> None:
        gel = self.lane_gel

        def fn(p):
            dividers = p.lanes_of(gel).dividers
            if i < len(dividers):
                del dividers[i]
                self._sync(p)
        self.edit("Delete Lane Divider", fn)
        self.selection = None

    def clear_dividers(self) -> None:
        gel = self.lane_gel

        def fn(p):
            l = p.lanes_of(gel)
            l.dividers.clear()
            l.centers.clear()
            p.set_lanes_of(l, gel)
        self.edit("Clear Lane Dividers", fn)
        self.selection = None

    def set_outer_lanes(self, on: bool) -> None:
        gel = self.lane_gel

        def fn(p):
            l = p.lanes_of(gel)
            l.outer_lanes = on
            p.set_lanes_of(l, gel)
            self._sync(p)
        self.edit("Edge Lanes", fn)

    def find_lanes(self, count: Optional[int] = None) -> None:
        """Find Lanes: evenly spaced lanes fitted to the gel with the lanes (side by side the chosen gel), with a divider between each
        two. count: how many lanes; None lets the spacing of the picture decide. It replaces the dividers there were, as one undo step,
        and is a suggestion like every automatic step: the note says to check them. The bands are looked for the way the picture looks
        (dark on light or light on dark), and the note says so when that isn't the setting."""
        self.settle()
        gel = self.lane_gel
        w = self.working if gel is None else self.strip_working(gel)
        if w is None:
            self._say_note("lanes", "That gel's picture isn't loaded.")
            self.view_changed.emit()
            return
        setting = self._bands_dark_setting(gel)
        looks_dark = ops.bands_look_dark(w)
        used = [1]   # which gels are looked at together, and how, is the core's (the command line finds the same lanes)

        def working(g):
            if g is None:
                return self.working
            other = self.strip_working(g)
            if gel is None and other is not None and (other.width, other.height) == (w.width, w.height):
                used[0] += 1
            return other
        fit = ops.find_lanes(self.project, working, count, gel)
        if len(fit.centers) < 2:
            self._say_note("lanes", f"Couldn't fit {count} lanes on this gel. Try another number, or place the dividers with the Lane tool."
                           if count is not None else "Couldn't find the lanes on this gel. Type how many there are and try again, or place "
                           "the dividers with the Lane tool.")
            self.view_changed.emit()
            return
        self.edit("Find Lanes", lambda p: ops.place_dividers(p, fit, w.width, w.height, gel))
        self.selection = None
        note = f"Found {len(fit.centers)} lanes, {int(sround(fit.pitch))} px apart"
        note += f", from {used[0]} gels that line up pixel for pixel." if used[0] > 1 else "."
        note += " Check the dividers: drag any that's off, Alt-click one to delete it."
        if looks_dark != setting:
            note += (' The bands look dark on a light background, but "Bands are dark on light" is off in the Figure tab.' if looks_dark else
                     ' The bands look bright on a dark background, so they were looked for that way. Turn off "Bands are dark on light" in '
                     "the Figure tab if that's right.")
        self._say_note("lanes", note)
        self.view_changed.emit()

    # ------------------------------------------------------------------------------------------------ ladder

    @property
    def preset(self) -> Optional[lib.LadderPreset]:
        """The library's ladder the figure has, always read from the project, so it is right after an undo or on another figure too.
        None for a ladder that isn't in the library (edited sizes, or one made elsewhere): no other ladder's name or table stands in
        for it. A figure without a ladder yet starts with the last one chosen."""
        lad = self.project.ladder
        if lad is not None and lad.name:
            return lib.find_by_display_name(lad.name)
        pr = lib.preset(str(self.settings.value("lastLadderPreset", "thermo-pageruler-prestained")))
        if pr is not None and lad is not None and lad.sizes is not None and not self._preset_has(pr, lad.sizes):
            return None   # a list without a name, and not this ladder's
        return pr

    @property
    def preset_id(self) -> Optional[str]:
        pr = self.preset
        return pr.id if pr is not None else None

    @staticmethod
    def _preset_has(pr: lib.LadderPreset, sizes: list) -> bool:
        """Whether sizes is this ladder's list, in any of its gel systems."""
        return sizes == pr.sizes or any(x.sizes == sizes for x in pr.systems)

    def snapped_y(self, x: float, y: float, free: bool) -> float:
        """Row y of the gel with the lanes, snapped to a band there unless free, and kept inside the rows its crop shows."""
        out = float(sround(y))
        if self.snapping and not free and self.dark is not None:
            w = self.project.lanes.width if self.project.lanes.width > 0 else 100
            c = self.crop
            s = snap_band(self.dark, x, y, w, rows=(c.y0, c.y1))
            out = s if s is not None else out
        return self.clamp_mark_y(out, None)

    @property
    def ladder_sizes(self) -> list[float]:
        p = self.project
        if p.ladder and p.ladder.sizes is not None:
            return p.ladder.sizes
        pr = self.preset
        if pr is None:
            return []
        key = (p.ladder.system if p.ladder else None) or self.settings.value("lastGelSystem")
        sys_ = pr.system(key) or (pr.systems[0] if pr.systems else None)
        return sys_.sizes if sys_ else pr.sizes

    def suggested_size(self, y: float, strip: Optional[int] = None) -> Optional[float]:
        """The size a new tick at y (in its gel) would get: rank from the top, through the gels that share its ladder,
        leaving out ticks a crop hides. A guess."""
        return ops.suggested_size(self.project, y, SimpleNamespace(sizes=self.ladder_sizes), strip)

    def add_tick(self, x: float, y: float, strip: Optional[int] = None) -> int:
        """A tick at y in its gel's own pixels (strip None = the gel with the lanes); x is the figure x clicked."""
        g = self.geometry
        lane = None if self.project.is_side_by_side else (g.lane_at(x, y if strip is None else self.crop.y0) if g else None)
        y = self.clamp_mark_y(y, strip)
        size = self.suggested_size(y, strip)
        pr = self.preset
        last_sys = self.settings.value("lastGelSystem")

        def fn(p):
            ops.add_tick(p, y, size, True, lane, (self.crop.x0 + self.crop.x1) / 2, strip)
            if pr is not None and p.ladder.name is None:
                p.ladder.name, p.ladder.unit = pr.display_name, pr.unit
                if p.ladder.sizes is None:
                    sys_ = pr.system(last_sys) or (pr.systems[0] if pr.systems else None)
                    p.ladder.sizes = list(sys_.sizes if sys_ else pr.sizes)
                    p.ladder.system = sys_.name if sys_ else None
        self.edit("Add Ladder Tick", fn)
        bands = self.project.ladder.bands if self.project.ladder else []
        return next((i for i, b in enumerate(bands) if b.y == y and b.size == size and b.strip == strip), len(bands) - 1)

    def ladder_find_lane(self, asked: int) -> int:
        """The lane Find Bands searches: the ladder's own once it has ticks, else the one asked for."""
        lad = self.project.ladder
        if lad is None or not lad.bands:
            return min(max(asked, 1), max(1, self.project.lane_count))
        return lad.lane

    def find_ladder_bands(self, lane: int) -> None:
        """Ticks every band found in lane `lane` of the chosen gel and guesses the sizes top-down from the ladder's list.
        All of it is a suggestion: the sizes are marked as guesses, and confirmed sizes are never re-assigned."""
        self.settle()   # an angle still being made: the bands are looked for in the pixels the gel will have
        k = self.active_strip
        dark = self.dark if k is None else self._strip(k, "dark")
        size = self.gel_size(k)
        if dark is None or size is None:
            self._say_note("ladder", "That gel's picture isn't loaded.")
            return
        rows = self.project.figure_rows(k, *size)
        sizes = self.ladder_sizes
        mid = (self.crop.x0 + self.crop.x1) / 2
        if ops.lane_columns(self.project, k, self.ladder_find_lane(lane)) is None:
            self._say_note("ladder", f"Place the lanes first: there is no lane {self.ladder_find_lane(lane)} yet.")
            return
        pr = self.preset
        last_sys = self.settings.value("lastGelSystem")
        result: list = []

        def fn(p):
            result.append(ops.find_ladder_bands(p, dark, k, lane, sizes, rows, mid))
            if pr is not None and p.ladder is not None and p.ladder.name is None:
                p.ladder.name, p.ladder.unit = pr.display_name, pr.unit
                if p.ladder.sizes is None:
                    sys_ = pr.system(last_sys) or (pr.systems[0] if pr.systems else None)
                    p.ladder.sizes = list(sys_.sizes if sys_ else pr.sizes)
                    p.ladder.system = sys_.name if sys_ else None
        self.edit("Find Ladder Bands", fn)
        self._say_note("ladder", result[0].summary(len(sizes)) if result and result[0] else None)

    def set_tick(self, i: int, size: Optional[float], ignore: Optional[bool] = None) -> None:
        """A size the user chose, so it's no longer a guess. With a size it is a ladder band, also one that was marked as none.
        When it corrects a guess, the sizes that are still guesses follow it, in the same step."""
        skip = ignore if ignore is not None else (None if size is None else False)
        sizes, followed = self.ladder_sizes, [0]

        def fn(p):
            if not p.ladder or i >= len(p.ladder.bands):
                return
            b = p.ladder.bands[i]
            before = b.size
            b.size, b.auto = size, False
            if skip is not None:
                b.ignore = skip
                if skip:
                    b.size = None
            if before is not None and b.size is not None and before != b.size:   # a tick that had no size corrects nothing
                followed[0] = ops.settle_guesses(p, b, sizes)
        self.edit("Set Band Size", fn)
        if followed[0]:
            what = "One other guessed size" if followed[0] == 1 else f"{followed[0]} other guessed sizes"
            self._say_note("ladder", f"{what} changed to agree with yours. Undo takes it all back.")
            self.view_changed.emit()

    def move_tick(self, i: int, y: float) -> None:
        def fn(p):
            if p.ladder and i < len(p.ladder.bands):
                b = p.ladder.bands[i]
                size = self.gel_size(b.strip)
                b.y = y if size is None else p.clamp_y(y, b.strip, *size)
        self.live(fn)

    def drag_tick(self, i: int, x: float, fy: float, free: bool) -> None:
        """Live, while tick i is dragged to figure row fy, snapping at figure column x: it stays in its own gel."""
        bands = self.project.ladder.bands if self.project.ladder else []
        if i >= len(bands):
            return
        g = self.shown_stack
        q = g.piece(bands[i].strip) if g is not None else None
        if q is not None:   # snaps in that gel's own ladder lane
            own = self._lane_x(self.project.ladder.lane if self.project.ladder else 1, q, fy)
            self.move_tick(i, self._snapped_in(q, x if own is None else own, fy, free))

    def end_tick_drag(self, i: Optional[int] = None, name: str = "Move Ladder Tick") -> Optional[int]:
        """The drag of tick i is over: the ticks are put in order again, and it's one undo step. Returns where tick i is
        now (the order may have changed under it)."""
        bands = self.project.ladder.bands if self.project.ladder else []
        moved = bands[i] if i is not None and i < len(bands) else None
        if self._gesture_start is not None and self.project.ladder:
            p = self.project
            bands.sort(key=lambda b: p.stack_key(b.strip, b.y))
            if moved is not None:
                i = next(j for j, b in enumerate(bands) if b is moved)
        self.end_gesture(name)
        return i

    def delete_tick(self, i: int) -> None:
        def fn(p):
            if p.ladder and i < len(p.ladder.bands):
                del p.ladder.bands[i]
        self.edit("Delete Ladder Tick", fn)
        self.selection = None

    def confirm_ticks(self) -> None:
        def fn(p):
            for b in (p.ladder.bands if p.ladder else []):
                b.auto = False
        self.edit("Confirm Band Sizes", fn)

    def assign_top_down(self) -> None:
        sizes = list(self.ladder_sizes)
        self.edit("Assign Sizes Top-Down", lambda p: p.assign_ladder(sizes))
        self._drop_selection("tick")   # the ticks are in order now: its number may mean another tick

    def set_own_ladder(self, on: bool) -> None:
        """The chosen gel's ladder sizes start again from the top of the list (on), or carry on from the gel above; the
        sizes are assigned top-down again either way, as Assign Top-Down does."""
        k = self.active_strip
        pr = self.preset
        if pr is not None:
            pr = copy.copy(pr)
            pr.sizes = list(self.ladder_sizes)
        self.edit("Own Ladder" if on else "Ladder From Gel Above", lambda p: ops.set_own_ladder(p, k, on, pr))
        self._drop_selection("tick")

    def _drop_selection(self, *kinds: str) -> None:
        """Clears the selection when it is one of these kinds (its number may mean another item after an edit)."""
        if self.selection and self.selection[0] in kinds:
            self.selection = None

    def set_ladder_sizes(self, text: str) -> None:
        sizes = ops.parse_sizes(text)
        pr = self.preset

        def fn(p):
            if p.ladder is None:
                p.ladder = Ladder(unit=pr.unit if pr else "kDa")
            p.ladder.sizes = sizes or None
            if pr is not None and not self._preset_has(pr, sizes):
                p.ladder.name = f"Custom (from {pr.display_name})"
        self.edit("Edit Ladder Sizes", fn)

    def choose_preset(self, pid: str) -> None:
        """Switches the ladder to another one of the library (its first gel system when it has several). Ticks that are there take its
        sizes top-down, as guesses: the ones they had, typed ones too, belong to the ladder it was. The ladder the figure has changes
        nothing."""
        pr = lib.preset(pid)
        if pr is None or self.project.ladder is not None and self.project.ladder.name == pr.display_name:
            return
        last_sys = self.settings.value("lastGelSystem")
        self.settings.setValue("lastLadderPreset", pid)

        def fn(p):
            if p.ladder is None:
                p.ladder = Ladder()
            sys_ = pr.system(p.ladder.system) or pr.system(last_sys)
            p.ladder.system = sys_.name if sys_ else None
            ops.apply_preset(p, pr)
        self.edit("Choose Ladder", fn)
        self._drop_selection("tick")   # the ticks are in order now: its number may mean another tick

    @property
    def system(self) -> Optional[lib.LadderSystem]:
        pr = self.preset
        return pr.system(self.project.ladder.system if self.project.ladder else None) if pr else None

    def choose_system(self, sid: str) -> None:
        pr = self.preset
        sys_ = next((s for s in (pr.systems if pr else []) if s.id == sid), None)
        if sys_ is None:
            return
        self.settings.setValue("lastGelSystem", sys_.name)
        self.edit("Gel & Buffer", lambda p: ops.apply_system(p, pr, sys_))

    def save_custom_ladder(self, name: str) -> None:
        sizes = list(self.ladder_sizes)
        if not sizes or not name.strip():
            return
        mine = lib.load_user()
        pid = "user-" + re.sub(r"[^a-z0-9]", "-", name.lower())
        mine = [m for m in mine if m.id != pid]
        mine.append(lib.LadderPreset(pid, name, "Mine", "", [], self.project.ladder.unit if self.project.ladder else "kDa",
                                     sizes, notes="Saved from a GelScribe project"))
        try:
            lib.save_user(mine)
        except OSError as e:
            self.message.emit(str(e))
            return
        unit = self.preset.unit if self.preset is not None else "kDa"

        def fn(p):
            if p.ladder is None:
                p.ladder = Ladder(unit=unit)
                p.ladder.sizes = sizes
            p.ladder.name = name
        self.edit("Name Ladder", fn)

    def set_ladder_side(self, side: str) -> None:
        def fn(p):
            if p.ladder is None:
                p.ladder = Ladder()
            p.ladder.side = side
        self.edit("Ladder Side", fn)

    def set_unit(self, unit: str) -> None:
        def fn(p):
            if p.ladder is None:
                p.ladder = Ladder()
            p.ladder.unit = unit
        self.edit("Ladder Unit", fn)

    def begin_placing_unit(self) -> None:
        """Place… in the Ladder tab: the next click on the figure sets the height of the unit label."""
        self.set_tool("select")   # a change of tool ends placing, so first
        self.placing_unit = True
        self.view_changed.emit()

    def _unit_spot(self, fy: float) -> tuple[Optional[int], float]:
        """Figure row fy as a row of the gel it falls in: that gel (None = the one with the lanes) and the row in its own
        pixels, kept inside the rows it shows. The unit label goes with its gel."""
        g = self.shown_stack   # (a gel on view by itself: the label goes on that gel)
        if g is not None and g.side_by_side:   # the unit label goes with the gel the figure's ladder sizes come from
            gels = [q.strip for q in g.pieces]
            q = next((q for q in g.pieces if self.project.is_ladder_label_gel(q.strip, gels)), None)
        else:
            q = g.piece_at_figure_y(fy) if g else None
        if q is None or q.strip is None:
            return None, self.clamp_mark_y(float(sround(fy)), None)
        return q.strip, self.clamp_mark_y(float(sround(q.to_piece(0, fy)[1])), q.strip)

    def set_unit_y(self, fy: Optional[float]) -> None:
        """Puts the unit label level with figure row fy (None = automatic, above the column of sizes)."""
        pr = self.preset

        def fn(p):
            if p.ladder is None:
                p.ladder = Ladder(unit=pr.unit if pr else "kDa")
            if fy is None:
                p.ladder.unit_y = p.ladder.unit_strip = None
            else:
                p.ladder.unit_strip, p.ladder.unit_y = self._unit_spot(fy)
        self.edit("Automatic Unit Label" if fy is None else "Place Unit Label", fn)
        self.placing_unit = False

    def move_unit(self, fy: float) -> None:
        """Live, while the unit label is dragged to figure row fy."""
        def fn(p):
            if p.ladder:
                p.ladder.unit_strip, p.ladder.unit_y = self._unit_spot(fy)
        self.live(fn)

    # ------------------------------------------------------------------------------------------------ names

    def add_name(self, y: float, text: str = "", strip: Optional[int] = None, live: bool = False) -> int:
        """A name at y in its gel's own pixels (strip None = the gel with the lanes). live: the step stays open for the text typed for
        it next (see name_added)."""
        y = self.clamp_mark_y(y, strip)
        if live:
            self.close_gesture()
            self.live(lambda p: ops.add_annotation(p, text, y, strip=strip))
            self._gesture_name = "Add Band Name"
        else:
            self.edit("Add Band Name", lambda p: ops.add_annotation(p, text, y, strip=strip))
        return len(self.project.annotations) - 1

    def drag_name(self, i: int, x: float, fy: float, free: bool) -> None:
        """Live, while name i is dragged to figure row fy, snapping at figure column x: it stays in its own gel."""
        if i >= len(self.project.annotations):
            return
        a = self.project.annotations[i]
        g = self.shown_stack
        q = g.piece(a.strip) if g is not None else None
        if q is not None:   # snaps in the lane of that gel next to the edge the name is on
            lanes = self.project.lane_numbers(a.strip)
            own = self._lane_x(lanes[0] if a.side == "left" else lanes[-1], q, fy) if len(lanes) else None
            self.move_name(i, self._snapped_in(q, x if own is None else own, fy, free))

    @property
    def adding_name(self) -> bool:
        """A name was just added by a click, and its step is still open for the text."""
        return self._gesture_start is not None and self._gesture_name == "Add Band Name"

    def name_added(self, i: int, text: str, marker: str) -> None:
        """The text typed for a name just added: one step with it."""
        def fn(p):
            if i < len(p.annotations):
                p.annotations[i].text, p.annotations[i].marker = text, marker
        self.live(fn)
        self.end_gesture("Add Band Name")

    def update_name(self, i: int, fn_a: Callable[[BandAnnotation], None]) -> None:
        def fn(p):
            if i < len(p.annotations):
                fn_a(p.annotations[i])
        self.edit("Edit Band Name", fn)

    def move_name(self, i: int, y: float) -> None:
        def fn(p):
            if i < len(p.annotations):
                a = p.annotations[i]
                size = self.gel_size(a.strip)
                a.y = y if size is None else p.clamp_y(y, a.strip, *size)
        self.live(fn)

    def delete_name(self, i: int) -> None:
        self.edit("Delete Band Name", lambda p: ops.delete_annotation(p, i))   # the other names keep their sizes
        self.selection = None

    def remember_name(self, name: str) -> None:
        name = name.strip()
        if not name:
            return
        self.recent_names = [n for n in self.recent_names if n != name and not (name.startswith(n) and len(n) < len(name))]
        self.recent_names.insert(0, name)
        self.recent_names = self.recent_names[:10]
        self.settings.setValue("recentNames", self.recent_names)

    def forget_name(self, name: str) -> None:
        self.recent_names = [n for n in self.recent_names if n != name]
        self.settings.setValue("recentNames", self.recent_names)

    # ------------------------------------------------------------------------------------------------ rotation, strict

    def set_rotation(self, degrees: float) -> None:
        d = min(max(degrees, -45), 45)
        k = self.active_strip
        if self._refuses_linked_rotation(d):
            return
        if k is not None:
            size = self.gel_size(k)
            if size is None:   # a gel that can't be read has no picture to turn
                return
            w, h = size
            self.edit("Rotate Gel", lambda p: ops.set_strip_rotation(p, k, d, w, h))
            return
        self.edit("Rotate", lambda p: ops.set_rotation(p, d, self.image_w, self.image_h))

    def set_strict(self, on: bool, strip: Optional[int] = _CHOSEN) -> None:
        """Keep original pixels on or off for one gel: the chosen one unless strip names another (None = the gel with the
        lanes)."""
        k = self.active_strip if strip is _CHOSEN else strip
        why = links.strict_problem(self.project, k) if on else None
        if why is not None:   # linked with gels that are rotated: it would turn back without them
            self._say_link_problem(why)
            return
        sizes = list(self.strip_sizes)

        def fn(p):
            if k is None:   # each gel has its own switch: those of an older project that follow the lanes gel keep what they were doing
                for s in p.strips:
                    if s.strict is None:
                        s.strict = p.strict
            ops.set_strict(p, on, self.image_w, self.image_h, sizes, k)
        self.edit("Keep Original Pixels" if on else "Adjust Pixels", fn)

    def straighten(self, a: tuple[float, float], b: tuple[float, float]) -> None:
        """Levels the line a→b (image pixels). In a Strict project this first asks to turn Strict off."""
        if math.hypot(b[0] - a[0], b[1] - a[1]) <= 20 or self.gel_size(self.active_strip) is None:
            return
        self._level(ops.leveling_angle(a, b))

    def _level(self, delta: float) -> None:
        """Turns the chosen gel by delta more, once the user has agreed when that means giving up its original pixels."""
        if abs(delta) < 0.01:
            return
        if self._refuses_linked_rotation(self.active_rotation + delta):   # before asking about Keep original pixels: that won't do
            return
        if self.active_strict:
            self.ask_straighten.emit(delta)
            return
        self.set_rotation(self.active_rotation + delta)

    @property
    def angle_guess(self) -> Optional[AngleGuess]:
        """Suggest Angle's answer while it is still about the gel on view as it stands: another gel, angle, turn or flip ends it."""
        g, now = self._angle_guess, self._crop_now(self._active_uid)
        return g if g is not None and now is not None and g.of == (now[0], now[2]) else None

    def suggest_angle(self) -> None:
        """Measures how far the chosen gel's bands are from level, in what the figure shows of it. Nothing turns until the user
        applies it."""
        self.settle()   # right after a turn the pixels are still those of the old angle
        k, w, now = self.active_strip, self.active_working, self._crop_now(self._active_uid)
        if w is None or now is None:
            return
        rect = self.crop if k is None else self.active_strip_rect or PixelRect(0, 0, w.width, w.height)
        found = tilt_inside(w.darkness(self.active_display.bands_dark), rect)
        turn = None if found is None else sround(found.degrees * 10) / 10   # the bands of a gel seldom agree better than a tenth
        if found is None:
            note = "The bands here are too few or too uneven to tell. Drag along a row with Straighten instead."
        elif not turn:
            note = "The bands are level already."
        elif found.is_rough:
            note = "The bands lean about this much, but they don't agree well. Check it against a row you trust."
        else:
            note = "Levels the bands."
        self._angle_guess = AngleGuess(turn or None, note, (now[0], now[2]))
        self.view_changed.emit()

    def apply_suggested_angle(self) -> None:
        g = self.angle_guess
        if g is not None and g.turn is not None:
            self._level(g.turn)

    @property
    def labels_that_dont_fit(self) -> Optional[int]:
        """How many lanes the labels are for, when the figure has another number of them. Groups alone may leave lanes at the end free."""
        p = self.project
        n = ql.lane_count(ql.shorthand(p))
        named = any(r.type == "lanes" and any(r.labels) for r in p.rows)
        return n if n > p.lane_count or (named and 0 < n < p.lane_count) else None

    def lane_columns(self) -> list:
        """The figure column each lane's label stands over, by lane number; None for a lane that isn't in view (as the layout has it)."""
        p, g = self.project, self.shown_stack
        if g is None:
            return []
        if g.side_by_side:
            return p.figure_lanes(g)[0]
        out = []
        for n in range(1, p.lane_count + 1):
            slot = p.lane_slot(n)
            x = p.lanes.centers[slot[1] - 1] if slot is not None and slot[0] is None else None
            out.append(x if x is not None and g.crop.x0 <= x <= g.crop.x1 else None)
        return out

    def confirm_straighten(self, delta: float) -> None:
        sizes, k, size = list(self.strip_sizes), self.active_strip, self.gel_size(self.active_strip)
        if size is None:
            return
        w, h = size

        def fn(p):
            ops.set_strict(p, False, self.image_w, self.image_h, sizes, k)
            if k is not None:
                ops.set_strip_rotation(p, k, p.strips[k - 1].rotate_deg + delta, w, h)
            else:
                ops.set_rotation(p, p.rotate_deg + delta, self.image_w, self.image_h)
        self.edit("Straighten", fn)

    # ------------------------------------------------------------------------------------------------ brightness & contrast

    @property
    def value_scale(self) -> ValueScale:
        """How the chosen gel's file stores its values, so the range can be shown in its own numbers."""
        w = self.active_working
        return w.source.scale if w else ValueScale(255)

    @property
    def imagej_range(self):
        w = self.active_working
        return w.source.imagej_range if w else None

    def _stats_key_of(self, w) -> tuple:
        """What the chosen gel's statistics are made from: its pixels and the part of it the figure shows."""
        k = self.active_strip
        c = self.active_strip_rect or self.crop
        gel_key = ("main", self._image_key) if k is None else (k, self._strip(k, "key"))
        return (gel_key, c.x0, c.y0, c.x1, c.y1)

    @property
    def gel_stats(self):
        """The chosen gel's values inside what the figure shows of it, kept until its pixels or crop change."""
        w = self.active_working
        if w is None:
            return None
        c = self.active_strip_rect or self.crop
        key = self._stats_key_of(w)
        if key != self._stats_key:
            if self._gesture_start is not None and self._stats is not None and self._stats_key[0] == key[0]:
                return self._stats   # while its crop or place is dragged the histogram waits: it's worked out again at the end
            self._stats = w.gel_stats(c)
            self._stats_key = key
        return self._stats

    @property
    def contrast_stats(self):
        """The statistics Brightness & Contrast works from: the chosen channel's own for a colour gel, else gel_stats."""
        i = CHANNEL_INDEX[self.contrast_channel]
        if i is None:
            return self.gel_stats
        w = self.active_working
        if w is None:
            return None
        key = self._stats_key_of(w) + (i,)
        if key != self._channel_stats_key:
            if (self._gesture_start is not None and self._channel_stats is not None
                    and self._channel_stats_key[0] == key[0]):
                return self._channel_stats
            self._channel_stats = w.channel_stats(i, self.active_strip_rect or self.crop)
            self._channel_stats_key = key
        return self._channel_stats or self.gel_stats

    @property
    def active_is_color(self) -> bool:
        """The chosen gel is a colour image (its channels can have ranges of their own)."""
        w = self.active_working
        return w is not None and w.source.channels == 3

    @property
    def _active_gel_key(self) -> str:
        """What channel_choice is remembered under: the gel's image, as active_strip is."""
        k = self.active_strip
        return "lanes" if k is None else "gel " + self._cache_key(self.project.strips[k - 1])

    @property
    def contrast_channel(self) -> str:
        """The channel Brightness & Contrast reads and sets, one of "all", "red", "green", "blue": all for a gray gel; for a colour
        gel the one chosen on it, else the first channel with a range of its own (red for an overlay), else all."""
        if not self.active_is_color:
            return "all"
        if self.channel_choice is not None and self.channel_choice[0] == self._active_gel_key:
            return self.channel_choice[1]
        ch = self.active_display.channels
        return "red" if ch.red is not None else "green" if ch.green is not None else "blue" if ch.blue is not None else "all"

    @contrast_channel.setter
    def contrast_channel(self, channel: str) -> None:
        self.channel_choice = (self._active_gel_key, channel)

    @property
    def contrast_display(self) -> DisplaySettings:
        """The chosen gel's display settings as the controls show them: with a channel chosen, its black and white (the shared
        ones while it has none of its own); gamma and invert are always the shared ones."""
        d = copy.copy(self.active_display)
        i = CHANNEL_INDEX[self.contrast_channel]
        own = None if i is None else (d.channels.red, d.channels.green, d.channels.blue)[i]
        if own is not None:
            d.black, d.white = own.black, own.white
        return d

    @property
    def histogram_display(self) -> DisplaySettings:
        """contrast_display as the pixels are drawn, for the line over the histogram: a channel can be inverted by itself (an
        overlay's)."""
        d = self.contrast_display
        i = CHANNEL_INDEX[self.contrast_channel]
        c = self.active_display.channels
        own = None if i is None else (c.red, c.green, c.blue)[i]
        if own is not None and own.invert:
            d.invert = not d.invert
        return d

    def display_range_text(self) -> str:
        """"5-503 of 65535", for the channel chosen."""
        s = self.value_scale
        lo, hi = self.contrast_display.range_in(s)
        return f"{s.format(lo)}\u2013{s.format(hi)} of {s.format(s.max_value)}"

    def export_range_text(self) -> str:
        """The range exports record: every channel's for a colour gel with ranges of its own ("red 6-23424, green 4-369, blue
        0-65535 of 65535"), else as display_range_text of the shared range."""
        d, s = self.active_display, self.value_scale
        if not (self.active_is_color and not d.channels.is_empty):
            lo, hi = d.range_in(s)
            return f"{s.format(lo)}\u2013{s.format(hi)} of {s.format(s.max_value)}"
        return render.range_text(d, s, True)[len("display range "):]

    def change_contrast(self, fn: Callable[[DisplaySettings], None], live: bool = False, levels: bool = True) -> None:
        """One brightness & contrast change. live follows a slider drag on screen; end_contrast_change then makes the drag one
        undo step. fn sees contrast_display. On a colour gel a change of the levels (levels; not gamma or invert, which every
        channel shares) goes to the chosen channel's own range, made on its first change that moves it; with All chosen it sets
        the shared range and takes every channel's own away, so all three show what the controls say."""
        k = self.active_strip
        channel = self.contrast_channel if levels and self.active_is_color else None

        def adjust(d: DisplaySettings) -> None:
            if channel is None:
                fn(d)
                return
            i = CHANNEL_INDEX[channel]
            if i is None:
                fn(d)
                # (a channel shown inverted because its scan has dark bands stays so: only the ranges are replaced)
                old, d.channels = d.channels, DisplayChannels()
                for c in ("red", "green", "blue"):
                    was = getattr(old, c)
                    if was is not None and was.invert:
                        setattr(d.channels, c, ChannelLevels(d.black, d.white, True))
                return
            name = ("red", "green", "blue")[i]
            had = getattr(d.channels, name)
            own = had or ChannelLevels(d.black, d.white)
            t = copy.copy(d)
            t.black, t.white = own.black, own.white
            fn(t)
            d.gamma, d.invert = t.gamma, t.invert
            if had is not None or t.black != own.black or t.white != own.white:
                setattr(d.channels, name, ChannelLevels(t.black, t.white, own.invert))

        def f(p):
            if k is not None:
                adjust(p.strips[k - 1].display)
                return
            adjust(p.display)
            p.view_enhance = False
        if live:
            self.live(f)
        else:
            self.edit("Brightness & Contrast", f)

    def end_contrast_change(self) -> None:
        self.end_gesture("Brightness & Contrast")

    def auto_contrast(self) -> None:
        """The darkest 0.1% of the gel (of the chosen channel) to black and the brightest 0.1% to white."""
        s = self.contrast_stats
        if s:
            def fn(d):
                d.black, d.white = s.auto
            self.change_contrast(fn)

    def reset_contrast(self) -> None:
        """As ImageJ's Reset: a 16-bit image's darkest to brightest value, the full scale for 8-bit. One channel's Reset leaves
        the shared gamma alone."""
        s = self.contrast_stats
        if not s:
            return
        w = self.active_working
        wide = w is not None and w.source.bits > 8
        all_channels = self.contrast_channel == "all"

        def fn(d):
            d.black, d.white = (s.range if wide else (0.0, 1.0))
            if all_channels:
                d.gamma = 1.0
        self.change_contrast(fn)

    def use_imagej_range(self) -> None:
        r, sc = self.imagej_range, self.value_scale
        if r:
            self.change_contrast(lambda d: d.set_range(r[0], r[1], sc))

    def show_brightness_contrast(self) -> None:
        self.inspector_visible = True
        self.inspector_tab = "figure"
        self.view_changed.emit()
        self.reveal.emit("contrast")

    def show_original_pixels(self) -> None:
        """The Figure tab at the Keep original pixels switch."""
        self.inspector_visible = True
        self.inspector_tab = "figure"
        self.view_changed.emit()
        self.reveal.emit("pixels")

    @property
    def mixed_contrast_note(self) -> Optional[str]:
        """For the Export tab, when the figure mixes gels that keep their original pixels with gels whose brightness & contrast go into
        the file: which ones those are, since gels that look alike on screen can then come out different. None otherwise."""
        p = self.project
        if self.shows_gel or self.pixels_kept != "some":
            return None
        names = [self.gel_name(k) for k in p.stack_order
                 if not p.is_strict(k) and not (p.display if k is None else p.strips[k - 1].display).is_identity]
        if not names:
            return None
        said = names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]
        return (f"{said} {'is' if len(names) == 1 else 'are'} adjusted and can differ in contrast from the gels with Keep original "
                "pixels on (Figure tab).")

    def request_contrast_for_export(self) -> None:
        if self.active_strict:
            self.ask_contrast_export.emit()

    def set_view_enhance(self, on: bool) -> None:
        self.edit("Enhance View" if on else "Normal View", lambda p: setattr(p, "view_enhance", on))

    # ------------------------------------------------------------------------------------------------ fill, crop, figure

    def set_fill(self, mode: str, value: Optional[float] = None) -> None:
        def fn(p):
            p.fill_mode = mode
            if value is not None:
                p.fill_value = min(max(value, 0), 1)
        self.edit("Fill", fn)

    def live_fill(self, value: float) -> None:
        """Live, while the custom gray is dragged; end_gesture makes it one undo step."""
        def fn(p):
            p.fill_mode, p.fill_value = "custom", min(max(value, 0.0), 1.0)
        self.live(fn)

    def live_crop(self, r: PixelRect) -> None:
        def fn(p):
            p.crop = r.normalized(self.image_w, self.image_h)
            self._sync(p)
        self.live(fn)

    def reset_crop(self) -> None:
        k = self.active_strip
        if k is not None:
            def rows(p):
                s = p.strips[k - 1]
                s.top = s.bottom = s.left = s.right = None
            self.edit("Reset Gel Crop", rows)
            return

        def fn(p):
            p.crop = None
            self._sync(p)
        self.edit("Reset Crop", fn)

    def fit_crop_to_lanes(self) -> None:
        def fn(p):
            p.crop = ops.suggest_crop(p, self.image_w, self.image_h)
            self._sync(p)
        self.edit("Fit Crop to Lanes", fn)

    def set_style(self, name: str, fn: Callable) -> None:
        self.edit(name, lambda p: fn(p.style))

    def set_bands_dark(self, on: bool) -> None:
        k = self.active_strip
        self.edit("Band Polarity",
                  lambda p: setattr(p.display if k is None else p.strips[k - 1].display, "bands_dark", on))

    # ------------------------------------------------------------------------------------------------ labels

    def quick_labels_typed(self) -> None:
        """Typing in Quick labels: the lanes follow every keystroke, and each pause (or leaving the field) is one
        undo step. What's typed is the whole truth, row titles included."""
        self.typing_quick = True

        def fn(p):
            ops.apply_quick_labels(p, self.quick_labels, keep_titles=False)
            p.style.text_sizes = {k: v for k, v in p.style.text_sizes.items()
                                  if not k.startswith(("lane.", "group.", "rowname."))}
        self.live(fn)
        self.last_error = None   # warnings wait for a pause: half-typed braces aren't mistakes
        self._quick_pause.start()

    def finish_quick_labels(self, normalize: bool = True) -> None:
        self._quick_pause.stop()
        if self.typing_quick:
            self.typing_quick = False
            self.end_gesture("Set Lane Labels")
            probe = self.project.copy()
            w = ops.apply_quick_labels(probe, self.quick_labels, keep_titles=False).warnings
            self.last_error = w[0] if w else None
        if normalize:
            self.quick_labels = ql.shorthand(self.project)
        self.changed.emit()

    def apply_quick_labels(self) -> None:
        result = {}

        def fn(p):
            result["r"] = ops.apply_quick_labels(p, self.quick_labels)
            p.style.text_sizes = {k: v for k, v in p.style.text_sizes.items()
                                  if not k.startswith(("lane.", "group.", "rowname."))}
        self.edit("Set Lane Labels", fn)
        w = result["r"].warnings if "r" in result else []
        self.last_error = w[0] if w else None
        self.quick_labels = ql.shorthand(self.project)
        self.changed.emit()

    def text_for(self, role: Role) -> str:
        p = self.project
        k = role.kind
        if k == "title":
            return p.title or ""
        if k == "rowName":
            return (p.rows[role.a].name or "") if role.a < len(p.rows) else ""
        if k == "laneLabel":
            r = p.rows[role.a] if role.a < len(p.rows) else None
            return r.labels[role.b - 1] if r and role.b <= len(r.labels) else ""
        if k == "groupLabel":
            r = p.rows[role.a] if role.a < len(p.rows) else None
            return r.groups[role.b].text if r and role.b < len(r.groups) else ""
        if k == "ladderLabel":
            b = p.ladder.bands[role.a] if p.ladder and role.a < len(p.ladder.bands) else None
            return f"{b.size:g}" if b and b.size is not None else ""
        if k == "ladderUnit":
            return p.ladder.unit if p.ladder else "kDa"
        if k == "annotation":
            return p.annotations[role.a].text if role.a < len(p.annotations) else ""
        return ""

    def set_text(self, role: Role, value: str) -> None:
        def fn(p):
            k = role.kind
            if k == "title":
                p.title = value
            elif k == "rowName" and role.a < len(p.rows):
                p.rows[role.a].name = value or None
            elif k == "laneLabel" and role.a < len(p.rows):
                r = p.rows[role.a]
                if len(r.labels) < role.b:
                    r.labels += [""] * (role.b - len(r.labels))
                r.labels[role.b - 1] = value
            elif k == "groupLabel" and role.a < len(p.rows) and role.b < len(p.rows[role.a].groups):
                p.rows[role.a].groups[role.b].text = value
            elif k == "ladderLabel" and p.ladder and role.a < len(p.ladder.bands):
                try:
                    p.ladder.bands[role.a].size = float(value.replace(",", "."))
                except ValueError:
                    pass
            elif k == "ladderUnit" and p.ladder:
                p.ladder.unit = value
            elif k == "annotation" and role.a < len(p.annotations):
                p.annotations[role.a].text = value
        self.edit("Edit Label", fn)

    def set_lane_label(self, lane: int, value: str) -> None:
        def fn(p):
            r = next((r for r in p.rows if r.type == "lanes"), None)
            if r is None:
                r = LabelRow("lanes")
                p.rows.insert(0, r)
            if len(r.labels) < lane:
                r.labels += [""] * (lane - len(r.labels))
            r.labels[lane - 1] = value
        self.edit("Lane Label", fn)

    def move_lane_label(self, src: int, dst: int) -> None:
        """The Lane labels list: a drag, or Move Up and Move Down."""
        self.edit("Move Lane Label", lambda p: ops.move_lane_label(p, src, dst))

    def add_row(self, kind: str) -> None:
        def fn(p):
            if kind == "lanes":
                if not any(r.type == "lanes" for r in p.rows):
                    p.rows.insert(0, LabelRow("lanes", labels=[""] * p.lane_count))
            else:
                n = max(p.lane_count, 1)
                p.rows.append(LabelRow("groups", groups=[LabelGroup("", [1, n])]))
        self.edit("Add Row", fn)

    def delete_row(self, r: int) -> None:
        def fn(p):
            if r < len(p.rows):
                del p.rows[r]
                p.style.text_sizes = {k: v for k, v in p.style.text_sizes.items()
                                      if not k.startswith(("lane.", "group.", "rowname."))}
        self.edit("Delete Row", fn)

    def set_row_name(self, r: int, name: str) -> None:
        def fn(p):
            if r < len(p.rows):
                p.rows[r].name = name or None
        self.edit("Row Title", fn)

    def add_group(self, r: int) -> None:
        def fn(p):
            if r >= len(p.rows):
                return
            last = max((g.last for g in p.rows[r].groups), default=0)
            n = max(p.lane_count, last + 1)
            first = min(last + 1, n)
            p.rows[r].groups.append(LabelGroup("", [first, first]))
        self.edit("Add Group", fn)

    def update_group(self, r: int, g: int, text: Optional[str] = None, first: Optional[int] = None,
                     last: Optional[int] = None) -> None:
        def fn(p):
            if r >= len(p.rows) or g >= len(p.rows[r].groups):
                return
            grp = p.rows[r].groups[g]
            if text is not None:
                grp.text = text
            a, b = grp.first, grp.last
            if first is not None:
                a = first
            if last is not None:
                b = last
            a, b = max(1, min(a, b)), max(1, max(a, b))
            grp.lanes = list(range(a, b + 1))
        self.edit("Edit Group", fn)

    def delete_group(self, r: int, g: int) -> None:
        def fn(p):
            if r < len(p.rows) and g < len(p.rows[r].groups):
                del p.rows[r].groups[g]
        self.edit("Delete Group", fn)

    def set_underline(self, r: int, on: bool) -> None:
        def fn(p):
            if r < len(p.rows):
                p.rows[r].underline = on
        self.edit("Underline", fn)

    def set_row_angle(self, row: int, degrees: float) -> None:
        """Stands the group labels of row row at an angle, any, brought into 0 ..< 360; the underline stays flat."""
        self.edit("Group Label Angle", lambda p: ops.set_row_angle(p, row, degrees))

    def set_label_angle(self, degrees: float) -> None:
        """Stands the lane labels at an angle, 0 (level) to 90 (straight up), for the whole figure."""
        self.edit("Label Angle", lambda p: ops.set_label_angle(p, degrees))

    @property
    def lane_label_overlap(self) -> Optional[str]:
        """Lane labels drawn over each other in the figure (or the gel) on view, and what helps: "turn" or "shorten"; None when none
        are."""
        l = self.shown_layout
        if self.working is None or l is None:
            return None
        return lane_label_overlap(self.project, l, self.image_w, self.image_h, self.shown_stack)

    def set_title(self, t: str) -> None:
        self.edit("Title", lambda p: setattr(p, "title", t or None))

    # sizes
    def set_kind_size(self, v: float, kind: str) -> None:
        self.edit("Text Size", lambda p: p.style.set_size_for_kind(v, kind))

    def set_label_size(self, v: float, role: Role) -> None:
        self.edit("Label Size", lambda p: p.style.set_size_for_label(v, role))

    def scale_all_text(self, delta: float) -> None:
        self.edit("Bigger Text" if delta > 0 else "Smaller Text", lambda p: p.style.scale_all(delta))

    def bump_text(self, delta: float) -> None:
        """The selected label, or all text when none is selected."""
        if self.selection and self.selection[0] == "text":
            role = self.selection[1]
            self.set_label_size(self.project.style.size_for(role) + delta, role)
        else:
            self.scale_all_text(delta)

    # ------------------------------------------------------------------------------------------------ reuse

    def scheme_text(self, positions: bool = False) -> str:
        return LabelScheme.of(self.project, positions).dumps()

    def paste_scheme(self, text: str, positions: bool) -> bool:
        try:
            s = LabelScheme.loads(text)
        except ValueError:
            return False
        if not positions:
            s.lanes = s.crop = None
            if s.ladder:
                s.ladder.bands, s.ladder.unit_y, s.ladder.unit_strip = [], None, None
        carried = [0]

        def fn(p):
            carried[0] = s.apply(p, self.image_w, self.image_h)
        self.edit("Paste Labels and Positions" if positions else "Paste Labels", fn)
        note = edit_notes.carried_note(carried[0])   # names that came without their places sit at the other gel's rows
        if note:
            self.say(note)
        else:
            self.say_done("Pasted labels and positions" if positions else "Pasted labels")
        self.selection = None   # the labels, ticks and names are other ones now
        self.quick_labels = ql.shorthand(self.project)
        return True

    def paste_lane_labels(self, text: str) -> bool:
        """Lane labels from the clipboard: quick-label text, or copied labels, of which only the rows are taken. False: nothing in it."""
        try:
            scheme = LabelScheme.loads(text)
        except ValueError:
            if not text.strip():
                return False
            self.quick_labels = text.strip()
            self.apply_quick_labels()
            return True

        def fn(p):
            p.rows = scheme.rows
            p.style.text_sizes = {k: v for k, v in p.style.text_sizes.items() if not k.startswith(("lane.", "group.", "rowname."))}
        self.edit("Paste Lane Labels", fn)
        self.quick_labels = ql.shorthand(self.project)
        self.view_changed.emit()
        return True

    def package_for_new_gel(self, path: Path) -> GelPackage:
        """The next gel's image, with this project's labels, titles, names and ladder."""
        pkg = new_scans.new_package(path, self.settings, licor=False)
        src = SourceImage(pkg.image_data)
        scheme = LabelScheme.of(self.project, False)
        if self.project.title == Path(self.project.image).stem:   # a title nobody typed is this gel's file name
            scheme.title = pkg.project.title
        w, h = pkg.project.working_size(src.width, src.height)   # (its orientation tag can have turned it)
        scheme.apply(pkg.project, w, h)
        return pkg

    # ------------------------------------------------------------------------------------------------ export

    @property
    def native_dpi(self) -> int:
        l = self.export_layout
        return int(sround(render.native_dpi(l))) if l else 0

    # What Export and Copy act on: the whole figure, or (a gel view) the gel on view alone, as its view shows it.

    @property
    def export_layout(self) -> Optional[FigureLayout]:
        return self.shown_layout

    @property
    def export_subject(self) -> Optional[str]:
        """What Export and Copy name: "Gel 2" for a gel on view, None for the whole figure."""
        return self.gel_name(self.active_strip) if self.shows_gel else None

    def export_title(self, fmt: str) -> str:
        """The Export menu's item for fmt ("PDF"): "PDF…" for the whole figure, "Export Gel 2 as PDF…" for a gel on view."""
        g = self.export_subject
        return f"Export {g} as {fmt}…" if g else f"{fmt}…"

    @property
    def copy_title(self) -> str:
        return f"Copy {self.export_subject or 'Figure'}"

    @property
    def export_base_name(self) -> str:
        """The suggested file name without its extension: the title (else the image's name), and " - Gel 2" for a gel on view."""
        p = self.project
        return (p.title or Path(p.image).stem) + (f" - {self.export_subject}" if self.export_subject else "")

    def exported_figure(self) -> stacked.StackedFigure:
        """The figure as it exports now: the whole figure, or the gel on view alone. Raises ImageError for one that can't be read."""
        fig = stacked.StackedFigure(self.project, self.working, self.strip_workings)
        if not self.shows_gel:
            return fig
        k = self.active_strip
        alone = fig.alone(k)
        if alone is None:
            raise ImageError(stacked.unreadable_message(self.project, k))
        return alone

    @property
    def guessed_export_sizes(self) -> int:
        """How many ladder sizes in what Export and Copy give now are still guesses."""
        l = self.export_layout
        return guessed_ladder_sizes(self.project, l) if self.working is not None and l is not None else 0

    @staticmethod
    def guessed_sizes_note(n: int) -> Optional[str]:
        """The Export tab's line about them (an export has no question marks: those are only on screen)."""
        return None if n == 0 else ("1 ladder size is still a guess. Exports don't mark it." if n == 1
                                    else f"{n} ladder sizes are still guesses. Exports don't mark them.")

    # the figure's size on paper

    #: the slider's limits for the gel's width, inches
    GEL_WIDTHS = (1.0, 8.0)

    @property
    def figure_size_text(self) -> Optional[str]:
        """"Figure: 128 × 96 mm", the page as it exports (the gel on view's, "Gel 2: …", when one is)."""
        l = self.export_layout
        if self.working is None or l is None:
            return None
        return f"{self.export_subject or 'Figure'}: {l.size[0] / 72 * 25.4:.0f} × {l.size[1] / 72 * 25.4:.0f} mm"

    @property
    def figure_width_note(self) -> Optional[str]:
        """Said with it when the width asked for can't be had: "143.1 mm wide is the closest to 85 mm with these labels." """
        l, asked = self.export_layout, self._width_asked
        if l is None or asked is None or tuple(l.size) != asked[1]:
            return None
        return f"{asked[1][0] / 72 * 25.4:.1f} mm wide is the closest to {asked[0]:.0f} mm with these labels."

    def set_figure_width(self, mm: float) -> None:
        """Sets the gel's width so the whole page comes out mm wide, text sizes as they are, in one undo step. As close as the slider's
        limits allow; figure_width_note says so when that isn't it."""
        now = self.export_layout
        if self.working is None or now is None:
            return
        target = mm / 25.4 * 72
        self._width_asked = None
        if abs(now.size[0] - target) > 0.05:
            q = self.project.copy()

            def page_width(w: float) -> float:
                q.style.gel_width_in = w
                g = (stacked.StackGeometry.alone(self.active_strip, q, self.image_w, self.image_h, self.strip_sizes) if self.shows_gel else None
                     ) or stacked.StackGeometry(q, self.image_w, self.image_h, self.strip_sizes)
                return make_layout(q, self.image_w, self.image_h, g).size[0]
            width = gel_width_for_page(target, *self.GEL_WIDTHS, page_width)
            self.edit("Figure Width", lambda p: setattr(p.style, "gel_width_in", width))
        l = self.export_layout
        if l is not None and abs(l.size[0] - target) / 72 * 25.4 > 0.2:
            self._width_asked = (mm, tuple(l.size))
        self.view_changed.emit()

    @property
    def resampled_export_dpi(self) -> Optional[float]:
        l = self.export_layout
        return render.resample_dpi(self.project.style.export_dpi, l) if l else None

    def request_export_dpi(self, dpi: Optional[float]) -> None:
        if dpi is None or self.export_layout is None or render.resample_dpi(dpi, self.export_layout) is None:
            self.set_export_dpi(None)
        elif any(stacked.keeps_original(self.project)) and self.resampled_export_dpi != dpi:
            self.ask_export_dpi.emit(dpi)
        else:
            self.set_export_dpi(dpi)

    def set_export_dpi(self, dpi: Optional[float]) -> None:
        self.edit("Native Resolution" if dpi is None else "Export Resolution",
                  lambda p: setattr(p.style, "export_dpi", dpi))

    def set_export_file_names(self, on: bool) -> None:
        """Whether exported files name each gel's image file in their notes and metadata (undoable)."""
        self.edit("File Names in Exports", lambda p: setattr(p, "export_file_names", on))

    def export_info(self, resampled: Optional[float] = None) -> render.ExportInfo:
        """The provenance note of the figure (or the gel on view) as it exports. Raises ImageError while its image can't be read."""
        self.settle()
        why = self._unreadable_export
        if why:
            raise ImageError(why)
        return self.exported_figure().info(resampled)

    @property
    def _unreadable_export(self) -> Optional[str]:
        """Why what Export gives can't be made: a gel's image that can't be read. On its own only that gel has to be there."""
        if not self.shows_gel:
            return self.unreadable_gel
        k = self.active_strip
        if self.gel_size(k) is not None and self.working is not None:
            return None
        return self.main_problem if k is None or self.working is None else stacked.unreadable_message(self.project, k)

    @property
    def export_problem(self) -> Optional[str]:
        """Why the figure can't be exported now: a gel's image that can't be read, or Strict with gels that can't be
        stacked untouched. None when it can."""
        if self._unreadable_export:
            return self._unreadable_export
        if not self.shows_gel and self.strict_problem:
            return (f"The gels that keep their original pixels must be stored the same way, but {self.strict_problem}. "
                    "Turn off Keep original pixels for a gel to export.")
        return None

    def export_bytes(self, fmt: str) -> bytes:
        """The whole figure, every gel included, or the gel on view alone. Raises ImageError while a gel's image can't be read, and
        ValueError when Strict can't stack the gels untouched."""
        self.finish_quick_labels(normalize=False)
        self.settle()   # exports wait for the exact pixels of an angle that is only being previewed
        if self._unreadable_export:
            raise ImageError(self._unreadable_export)
        if self.export_problem:
            raise ValueError(self.export_problem)
        return self.exported_figure().export(fmt)

    def _digest(self, data: bytes) -> str:
        """The SHA-256 of an image's bytes: known from its decoded copy, else worked out once (they never change)."""
        if self.source is not None and self.source.data is data:
            return self.source.sha256
        for c in self._strip_cache.values():
            if c["source"].data is data:
                return c["source"].sha256
        hit = self._digests.get(id(data))
        if hit is None or hit[0] is not data:
            hit = self._digests[id(data)] = (data, hashlib.sha256(data).hexdigest())
        return hit[1]

    def _intact(self, data: Optional[bytes], recorded: Optional[str]) -> Optional[bool]:
        """Whether an image still matches the fingerprint taken when it was added (None if none was recorded)."""
        if recorded is None:
            return None
        return data is not None and self._digest(data) == recorded

    def image_intact(self) -> Optional[bool]:
        return self._intact(self.image_data, self.project.image_sha256) if self.has_image else None

    def changed_warnings(self, names: bool = True) -> list[str]:
        """One line per gel whose image no longer matches the SHA-256 taken when it was added (render.changed_warnings):
        what the app says before it exports or copies a figure, and (without the file names when the project leaves them
        out) what the figure's note starts with."""
        if not self.has_image:
            return []
        data = [self.image_data] + [self.strip_images.get(s.image) for s in self.project.strips]
        if self.shows_gel:   # only the gel on view goes out
            data = [d if i == (self.active_strip or 0) else None for i, d in enumerate(data)]
        return render.changed_warnings(self.project, [self._digest(d) if d is not None else None for d in data], names)

    def gels_intact(self) -> list[tuple[str, Optional[bool]]]:
        """Every gel against the fingerprint taken when it was added: (name, intact or None if none was recorded)."""
        if not self.has_image:
            return []
        p = self.project
        out = [(self.gel_name(None), self._intact(self.image_data, p.image_sha256))]
        out += [(self.gel_name(k + 1), self._intact(self.strip_images.get(s.image), s.image_sha256))
                for k, s in enumerate(p.strips)]
        live = {id(self.image_data), *(id(d) for d in self.strip_images.values())}
        self._digests = {k: v for k, v in self._digests.items() if k in live}
        return out

    def adopt_images(self, paths: list[Path]) -> list[str]:
        """The first image starts the project; any others are stacked under it as more gels, in order. Returns what
        couldn't be added (see add_gels)."""
        if not paths:
            return []
        self.adopt_image(paths[0])
        failed = self.add_gels(paths[1:])
        if len(paths) > 1:
            self.choose_gel(None)   # the gel that has the lanes first
            self.choose_tab("figure")
        return failed
