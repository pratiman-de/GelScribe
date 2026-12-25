"""gelscribe: GelScribe without a window, the same command-line tool as the Mac app's (without its MCP server).

    python -m gelscribe.cli COMMAND ...
    GelScribe.bat COMMAND ...      on Windows, through the Python GelScribe was set up with
    ./GelScribe.sh COMMAND ...     on a Mac or Linux, the same way

Only the output asked for goes to stdout, so it can be piped; messages and warnings go to stderr. Exit status: 0 done,
1 failed, 2 a usage mistake."""
from __future__ import annotations

import contextlib
import hashlib
import json
import math
import os
import re
import sys
import traceback
from pathlib import Path
from typing import Optional

from . import __version__

COMMANDS = ("new", "edit", "render", "detect", "presets", "verify", "figures")
HELP = ("help", "-h", "--help")
FORMATS = ("pdf", "png", "tiff", "tif", "svg")
MARKERS = ("arrow", "tick", "bracket", "none")

USAGE = """\
usage:
  gelscribe new IMAGE [-o OUT.gelscribe]      make a project around an image (original copied byte-for-byte); never over an existing one
                [--channels both|700|800]   IMAGE may be a LI-COR zip (X_700.TIF and X_800.TIF inside): both channels and
                                      their colour overlay (700 red, 800 green), the default, or one channel only
                [--no-overlay]        a LI-COR zip's two channels without their overlay (still linked as one scan)
  gelscribe render PROJECT [-o STEM] [--formats pdf,png,tiff,svg] [--dpi N|native]   (other than native resamples the gel)
                                      without -o the files are named PROJECT.figure (PROJECT - FIGURE NAME in a project
                                      with several figures)
                [--gel N]             gel N alone (counted from the top), with the figure's labels, as the app's view of that gel
                                      shows it (of --figure N's figure); without -o the files are named PROJECT - Gel N, with
                                      the figure's name before "Gel N" in a project with several figures
                [--figure N | --all-figures]   figure N of the project (1 by default), or every figure: one set of files
                                      per figure, named "PROJECT - FIGURE NAME", into the folder -o names (the project's
                                      own folder without it)
  gelscribe edit PROJECT [--arrangement top-to-bottom|side-by-side]   how the gels sit: stacked (the default) or left to right
                                      in stack order, each gel with its own lanes (--gel N --dividers / --auto-lanes set gel N's),
                                      lanes numbered across the figure; --align auto, --shift and --scale then act vertically.
                                      Changing it starts each gel's shift and scale over (0 and 1): line the gels up again
                [--dividers X,X,… | --auto-lanes N]   the lanes: a line in each gap between them, or N lanes found in the picture.
                                      Stacked gels share the lanes of one gel, so leave --gel out
                [--labels "µM: ladder|0{L|P}|50{L|P}|…"]
                [--row-name µM] [--preset ID] [--system GEL] [--ticks Y,Y,…] [--no-snap] [--name TEXT@Y[:arrow|tick|bracket|none]]…
                [--measure X,Y[:NAME]]…   a box around the band at that point (found from the image: check it), to measure it
                [--box X0,Y0,X1,Y1[:NAME]]…   a box of your own (columns X0 to X1, rows Y0 to Y1); both with --gel N for gel N
                [--clear-boxes]   take every box out first
                [--loading-control NAME|none]   the boxes with this name are the loading control: --measurements then also gives each
                                      other box's signal divided by the control in its lane
                [--box-background border|above-below|none] [--box-border PX]   what is taken off each pixel: the median of a border
                                      PX wide around the box (3 by default), the average of the PX rows right above and
                                      below it (for a smeared lane), or nothing
                [--measurements OUT.csv|-]   write the measured boxes as CSV (- prints them): lane, sample (what the
                                      lane's labels say), area, mean, background and signal = Σ (pixel − background) toward
                                      the band, in the image file's own values.
                                      A box on a gel that can't be read is left out, with a message and exit status 1
                [--find-ladder LANE]   tick every band found in that lane and give them the ladder's sizes from the top, as
                                      guesses (a ladder that has ticks keeps its own lane); with --gel N, on gel N. Check the result.
                                      A band too faint to count is ticked when the spacing fits one there, and a size with no band
                                      is left out. It says so when the sizes for another gel and buffer fit better
                [--title T] [--crop X0,Y0,X1,Y1|fit]   with --gel N: that gel's own crop (columns and rows in its own pixels)
                [--strict on|off]   keep original pixels: for the gel with the lanes, or for gel N with --gel N (each gel has its own;
                                      a gel that doesn't is stretched, rotated and takes its brightness & contrast into exports)
                [--separator black|white|#RRGGBB]   the colour of the line between stacked gels (a gray figure takes its brightness)
                [--separator-width PT]   how thick that line is, 0.25 to 10 points (without it, as thick as the figure's lines)
                [--label-angle DEG]   stand the lane labels at an angle: 0 flat, 90 straight up, any angle to 360; other text stays flat
                [--group-angle DEG]   the same for every row of group labels (the labels over several lanes); underlines stay flat
                [--rotate DEG] [--fill background|white|0-255]   (rotation and fill need --strict off for that gel; a positive
                                      angle turns the gel counterclockwise, a negative one clockwise)
                [--scheme-from PROJECT [--with-positions]]      reuse another gel's labels, names, ladder, type
                [--turn 90|180|270]   (a lossless quarter or half turn clockwise, for a scan made the wrong way round; a quarter
                                      turn clears that gel's lanes, ticks, names, boxes and crop)
                [--flip none|horizontal|vertical|both]   (mirror the gel as shown, after any --turn, lossless, for a membrane
                                      turned over in the transfer; marks go with the image)
                [--add-gel IMAGE]…    another gel (or piece of a cut membrane), stacked at the bottom with a line above; it
                                      starts with --strict off, so --align auto can stretch it into line
                [--add-overlay RED,GREEN]   a colour gel made from two gray scans of the same size (gel numbers from the top,
                                      after any --add-gel): RED's levels in red, GREEN's in green, overlap yellow, written into
                                      the project as a 16-bit RGB TIFF and stacked at the bottom, lined up like the gel with the
                                      lanes when it is one of the two, else like gel RED, each channel with its gel's
                                      brightness & contrast
                [--remove-gel N] [--order N,N,…]   take gel N out; stack the gels in this order (numbers from the top)
                [--shift PX]          where the gel with the lanes sits sideways in the figure (whole pixels; its lane dividers, labels,
                                      ticks and names go with it, and no other gel moves); with --gel N, where gel N sits
                [--gel N [--rows Y0,Y1] [--scale S] [--align auto]]   gel N, counted from the top: its rows, and lining
                                      its lanes up wherever the gel with the lanes sits; --crop, --shift, --ticks, --name, --rotate,
                                      --turn, --flip and --strict then apply to it. Side by side, --scale sizes the gel (one size both ways,
                                      0.01 to 100) and --align auto sizes it by the ladder bands both gels have, else to the same
                                      height as the gel with the lanes (a gel that keeps its original pixels is only lined up by the tops);
                                      gels are sized like that when added side by side and when this arrangement is chosen
                [--own-ladder on|off]   the gel's ladder sizes start again from the top instead of carrying on from the
                                      gel above (the gel with the lanes, or gel N with --gel N)
                [--gel N --linked on|off]   overlay gel N and the two scans it was made from share one turn, flip, rotation
                                      and crop (top to bottom also the shift and stretch): a change to any of the three goes to
                                      all of them. New overlays start linked; on makes the others like the gel with the lanes
                                      when it is one of them, else like the red scan
                [--gel N --same-scan-as M|none]   gel N is the other channel of gel M's scan (a LI-COR 700 and 800: two gray
                                      scans of one membrane, the same size): they share crop, rotation, turn, flip, ladder ticks and,
                                      side by side, lanes, so a ladder band is at the same pixel in both. Gel N is made like gel M.
                                      none unlinks it. A gel added as X_800 next to X_700 (or the other way round, any
                                      letter case, gray, the same size) is linked like this from the start
                [--file-names on|off]   whether exported files carry each gel's file name (off: the SHA-256 fingerprints stay)
                [--figure N]          the figure every other option acts on (1 by default); each figure of a project has its
                                      own gels, lanes, labels, ladder, names, boxes and export settings
                [--figure-name T]     the figure's name (empty: its default, "Figure N")
  gelscribe edit PROJECT --add-figure IMAGE [--figure-name T] [--channels both|700|800]   a new figure at the end, made
                                      from IMAGE as `new` makes a project (a LI-COR zip too); prints its number and name
  gelscribe edit PROJECT --remove-figure N    take figure N out (its images go unless another figure uses them)
  gelscribe edit PROJECT --figure-order N,N,… put the figures in this order (numbers as they are now, first first)
  gelscribe figures PROJECT                   list the figures: number, name, number of gels, the top gel's image
  gelscribe detect IMAGE [--lanes N]          suggest lanes and ladder bands (JSON)
  gelscribe presets                           list ladder presets
  gelscribe verify PROJECT                    check the images still match their recorded SHA-256, and can be read
                                      (every figure's; with several figures, each line says which)
  gelscribe --version                         the version
  gelscribe help                              this text

Positions are image pixels from the top-left corner, x to the right and y down (in the turned and rotated image).
render writes STEM.pdf, STEM.png, …
"""


#: after a mistake in the command
SEE_HELP = "See `gelscribe help` for every command and option.\n"


class UsageError(Exception):
    pass


class CommandError(Exception):
    pass


def say(text: str) -> None:
    print(text, file=sys.stderr, flush=True)


def warn(text: str) -> None:
    say(f"warning: {text}")


# ---------------------------------------------------------------------------------------------------- arguments


class Args:
    """The Mac tool's way: an option takes the next word as its value, even one starting with - (--rotate -2.5),
    and options can come before or after the file, in any order."""

    def __init__(self, words: list[str]):
        self.words = list(words)

    def option(self, name: str) -> Optional[str]:
        if name not in self.words:
            return None
        i = self.words.index(name)
        if i + 1 >= len(self.words):
            raise UsageError(f"{name} needs a value")
        value = self.words[i + 1]
        del self.words[i:i + 2]
        if name in self.words:
            raise UsageError(f"{name} was given twice")
        return value

    def options(self, name: str) -> list[str]:
        out = []
        while name in self.words:
            i = self.words.index(name)
            if i + 1 >= len(self.words):
                raise UsageError(f"{name} needs a value")
            out.append(self.words[i + 1])
            del self.words[i:i + 2]
        return out

    def flag(self, name: str) -> bool:
        found = name in self.words
        self.words = [w for w in self.words if w != name]
        return found

    def nothing_else(self) -> None:
        if self.words:
            raise UsageError(f"unexpected {self.words[0]}")

    def file(self, what: str) -> str:
        """The one file the command works on, once its options are taken out."""
        for w in self.words:
            if w.startswith("-") and len(w) > 1:
                raise UsageError(f"unknown option {w}")
        if not self.words:
            raise UsageError(f"which {what}?")
        if len(self.words) > 1:
            raise UsageError(f"one {what} at a time (also got {self.words[1]})")
        return self.words[0]


def number(text: str, message: str) -> float:
    try:
        v = float(text)
    except ValueError:
        raise CommandError(message) from None
    if not math.isfinite(v) or abs(v) > 1e9:
        raise CommandError(message)
    return v


def numbers(text: str, message: str) -> list[float]:
    return [number(t, message) for t in text.split(",") if t.strip()]


def whole(text: str, message: str) -> int:
    if not re.fullmatch(r"[+-]?[0-9]+", text.strip()):
        raise CommandError(message)
    v = int(text)
    if abs(v) > 1_000_000_000:
        raise CommandError(message)
    return v


def on_off(name: str, text: Optional[str]) -> Optional[bool]:
    """on or off, in any letter case; anything else is a mistake."""
    if text is None:
        return None
    if text.lower() not in ("on", "off"):
        raise CommandError(f"{name} wants on or off")
    return text.lower() == "on"


def num(v: float):
    """A JSON number: 60 rather than 60.0."""
    v = float(v)
    return int(v) if v.is_integer() else v


def plural(n: int, word: str) -> str:
    return f"{n} {word}" + ("" if n == 1 else "s")


def gui() -> None:
    """Text is measured with Qt, which needs a GUI application object (no window is shown). Off-screen on a Mac and
    Linux, so there's no Dock icon and no display is needed; on Windows the usual platform, so text is measured exactly
    as in the app."""
    if sys.platform != "win32":
        os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
    from PySide6.QtGui import QGuiApplication
    global _app
    _app = QGuiApplication.instance() or QGuiApplication(["gelscribe"])


_app = None


def need(path: Path, what: str) -> None:
    if not path.exists():
        raise CommandError(f"{path}: no such {what}")


def read_project(path: Path):
    """One figure, to look at: of a project with several the first."""
    from .core.package import GelPackage
    need(path, "project")
    return GelPackage.read(path)


def project_folder(path: Path) -> Optional[Path]:
    """The .gelscribe folder, or None for a bare JSON config."""
    from .core.package import INDEX_FILE, PROJECT_FILE
    if path.is_dir():
        return path
    return path.parent if path.name in (PROJECT_FILE, INDEX_FILE) else None


def is_package(path: Path) -> bool:
    """A .gelscribe project (a folder, or the project.json inside one; the extension in any letter case), as opposed to a
    bare JSON config that sits next to its image."""
    from .core.package import EXTENSION
    folder = project_folder(path)
    return folder is not None and (path.is_dir() or folder.suffix.lower() == EXTENSION)


def write_atomically(dest: Path, data: bytes) -> None:
    tmp = dest.with_name(dest.name + ".tmp")
    tmp.write_bytes(data)
    os.replace(tmp, dest)


def say_opening_notes(data: bytes, name: str) -> None:
    """What an image's file itself asked for or left out, said when it comes into a project."""
    from .core.package import opening_notes
    for note in opening_notes(data):
        say(f"{name}: {note}")


def say_overlay_notes(p, first: int = 1) -> None:
    """The overlay gels GelScribe made that show a scan inverted."""
    from .core.overlay import note
    for k in range(first, len(p.strips) + 1):
        text = note(p, k)
        if text:
            say(f"gel {p.position_of(k) + 1}: {text}")


def refuse_unless_writable(dest: Path, project: Path, originals: set, makes_folder: bool = False) -> None:
    """Checks, before anything is written, that dest is a file the tool may write: never inside a project (this one or another), never
    the project itself, never over one of its original images (originals: their SHA-256), in a folder that is there (makes_folder: it
    will be made)."""
    from .core.package import is_inside_project, name_key
    d = Path(os.path.realpath(dest))
    own = Path(os.path.realpath(project_folder(project) or project))
    if own.is_dir() and name_key(str(d)).startswith(name_key(str(own) + os.sep)):
        raise CommandError(f"won't write {dest} inside the project")
    if is_inside_project(dest, or_self=True):
        raise CommandError(f"won't write {dest} inside a GelScribe project")
    if name_key(str(d)) == name_key(str(own)):
        raise CommandError(f"won't overwrite {dest}: it's the project")
    if d.is_dir():
        raise CommandError(f"{dest} is a folder")
    if d.is_file():
        if hashlib.sha256(d.read_bytes()).hexdigest() in originals:
            raise CommandError(f"won't overwrite {dest}: it's an original image")
    elif not makes_folder:
        folder = Path(os.path.abspath(dest)).parent
        if not folder.exists():
            raise CommandError(f"the folder {folder} doesn't exist")
        if not folder.is_dir():
            raise CommandError(f"{folder} is a file, not a folder")


class HeldProject:
    """A project held for one edit, from before it is read until it is written: other gelscribe commands wait, and what GelScribe's own
    window (which doesn't wait) saves in between is seen before writing."""

    def __init__(self, path: Path):
        from .core import project_lock
        from .core.figures import json_on_disk
        self.path = project_folder(path) or path
        self._lock = project_lock.hold(self.path)
        if self._lock is None:
            warn("couldn't make a lock file, so don't run another edit of this project at the same time")
        try:
            self._before = json_on_disk(self.path)
        except BaseException:
            self.let_go()
            raise

    def fail_if_changed(self) -> None:
        from .core.figures import json_on_disk
        if json_on_disk(self.path) != self._before:
            raise CommandError(f"{self.path.name} was changed by another program (GelScribe itself, perhaps) while this edit was being "
                               "made, so nothing was written. Run the command again.")

    def let_go(self) -> None:
        if self._lock is not None:
            self._lock.release()

    def __enter__(self) -> "HeldProject":
        return self

    def __exit__(self, *_) -> None:
        self.let_go()


def licor_channels(text: Optional[str]) -> Optional[str]:
    """--channels, in any letter case."""
    if text is not None and text.lower() not in ("both", "700", "800"):
        raise CommandError("--channels must be both, 700 or 800.")
    return text.lower() if text is not None else None


# ---------------------------------------------------------------------------------------------------- commands


def cmd_new(a: Args) -> int:
    from .core import project_lock
    from .core.licor_zip import LicorZipError, is_zip_data, read_licor_zip
    from .core.overlay import OverlayError
    from .core.package import EXTENSION, GelPackage, is_inside_project
    out = a.option("-o")
    channels = a.option("--channels")
    no_overlay = a.flag("--no-overlay")
    image = Path(a.file("IMAGE"))
    channels = licor_channels(channels)
    need(image, "image")
    dest = Path(out) if out else image.with_suffix(EXTENSION)
    if is_inside_project(dest):
        raise CommandError(f"won't make a project inside another one ({dest}); choose another place with -o")
    lock = project_lock.hold(dest)
    try:
        # never over an existing project: it would lose its lanes, labels and ticks (an empty folder is fine to fill)
        if dest.exists() and (not dest.is_dir() or any(dest.iterdir())):
            raise CommandError(f"{dest} already exists; choose another name with -o")
        data = image.read_bytes()
        if not is_zip_data(data):   # a LI-COR export is known by its first bytes, whatever its name says
            if channels is not None:
                raise CommandError("--channels is only for a LI-COR zip.")
            if no_overlay:
                raise CommandError("--no-overlay is only for a LI-COR zip.")
            GelPackage.create(data, image.name).write(dest)
            print(os.path.abspath(dest))
            say_opening_notes(data, image.name)
            return 0
        try:   # all in memory: nothing is written unless every step worked
            scan = read_licor_zip(data, image.name)
            pkg = GelPackage.create_from_licor_scan(scan, channels or "both", not no_overlay)
        except (LicorZipError, OverlayError) as e:
            raise CommandError(str(e)) from None
        pkg.write(dest)
    finally:
        if lock is not None:
            lock.release()
    print(os.path.abspath(dest))
    p = pkg.project
    for n, k in enumerate(p.stack_order):   # every gel made, the overlay as `edit --add-overlay` says it
        if k is not None and p.strips[k - 1].overlay is not None:
            say(f"gel {n + 1}: {p.strips[k - 1].image}, gel 1 in red and gel 2 in green")
        else:
            say(f"gel {n + 1}: {p.image if k is None else p.strips[k - 1].image}")
    say_overlay_notes(p)
    if (channels or "both") == "both" and (scan.c700 is None or scan.c800 is None):   # given or not
        say(f"Only the {'800' if scan.c700 is None else '700'} channel is in the zip.")
    return 0


def working_size(size: tuple[int, int], turn: int) -> tuple[int, int]:
    """An image's size after its quarter turns (rotation keeps the canvas)."""
    return size if turn % 2 == 0 else (size[1], size[0])


def stacked_figure(pkg, gel_n: Optional[int] = None, about: str = ""):
    """The figure of a package, or with gel_n that gel alone (counted from the top): then only its own image has to be readable."""
    import io

    from PIL import Image

    from .core import strips
    from .core.image import ImageError, SourceImage, WorkingImage
    p = pkg.project
    if gel_n is None:
        return strips.StackedFigure(p, WorkingImage(strips.main_image(pkg), p), strips.strip_images(pkg))
    order = p.stack_order
    if not 1 <= gel_n <= len(order):
        raise CommandError(f"there's no gel {gel_n}: the figure has {len(order)}")
    k = order[gel_n - 1]
    others = [None] * len(p.strips)
    if k is not None:
        try:
            others[k - 1] = WorkingImage(SourceImage(pkg.strip_data(k) or b""), p.strip_project(k))
        except ImageError:
            raise CommandError(strips.unreadable_message(p, k)) from None
    try:
        main = WorkingImage(strips.main_image(pkg), p)
    except ImageError as e:
        if k is None:
            raise
        # only the size of the gel with the lanes is needed here: taken to be this gel's when its image can't be read
        own = others[k - 1]
        say(f"{about}{e} It was taken to be as large as gel {gel_n}: check where the lanes are.")
        w = max(own.width, int(p.crop.x1) if p.crop else 0)
        h = max(own.height, int(p.crop.y1) if p.crop else 0)
        blank = io.BytesIO()
        Image.new("L", (w, h), 255).save(blank, "PNG")
        from .core.model import GelProject
        main = WorkingImage(SourceImage(blank.getvalue()), GelProject(image=p.image))
    fig = strips.StackedFigure(p, main, others).alone(k)
    if fig is None:
        raise CommandError(strips.unreadable_message(p, k))
    return fig


def cmd_render(a: Args) -> int:
    from .core.figures import FigureSet
    from .core.image import ImageError
    stem = a.option("-o")
    formats_text = a.option("--formats")
    dpi_text = a.option("--dpi")
    figure_text = a.option("--figure")
    all_figures = a.flag("--all-figures")
    gel_text = a.option("--gel")
    path = Path(a.file("PROJECT"))
    if figure_text is not None and all_figures:
        raise UsageError("--figure and --all-figures don't go together")
    if gel_text is not None and all_figures:
        raise UsageError("--gel and --all-figures don't go together")
    # every value is checked before anything is read or written
    gel_n = whole(gel_text, "--gel wants a gel number (1 is the top gel)") if gel_text is not None else None
    figure_n = whole(figure_text, "--figure wants a figure number (1 is the first)") if figure_text is not None else None
    formats: list[str] = []
    for f in ("pdf,png,svg" if formats_text is None else formats_text).split(","):
        f = f.strip().lower()
        if f and f not in FORMATS:
            raise CommandError(f"unknown format {f} (pdf, png, tiff or svg)")
        if f and f not in formats:
            formats.append(f)
    if not formats:
        raise CommandError("--formats is empty")
    asked = None
    native_only = dpi_text is not None and dpi_text.lower() == "native"
    if dpi_text is not None and not native_only:
        asked = number(dpi_text, "--dpi wants a number or native")
        if not 1 <= asked <= 10_000:
            raise CommandError("--dpi wants a number from 1 to 10000, or native")
    need(path, "project")
    figures = FigureSet.read(path)
    if figure_n is not None and not figures.has(figure_n):
        raise CommandError(figures.no_figure_message(figure_n))
    chosen = list(range(1, figures.count + 1)) if all_figures else [figure_n or 1]

    def about(n: int) -> str:   # with every figure, a message about one of them says which
        return f"figure {n}: " if all_figures and figures.count > 1 else ""
    project = Path(os.path.abspath(project_folder(path) or path))
    stems = figures.export_stems(project.stem)
    if all_figures:
        folder = Path(stem) if stem is not None else project.parent
        if folder.exists() and not folder.is_dir():
            raise CommandError(f"{folder} is a file, not a folder")
        bases = [str(folder / x) for x in stems]
    elif stem is not None:   # "-o x.png" means x.png, not x.png.png
        ext = Path(stem).suffix.lower().lstrip(".")
        known = ext in formats or (ext in ("tif", "tiff") and any(f in ("tif", "tiff") for f in formats))
        bases = [str(Path(stem).with_suffix("")) if known else stem]
    elif figures.count > 1:   # named as --all-figures names them, so one figure's files never replace another's
        bases = [str(project.parent / stems[chosen[0] - 1]) + (f" - Gel {gel_n}" if gel_n is not None else "")]
    else:
        bases = [str(project.with_suffix("")) + (f" - Gel {gel_n}" if gel_n is not None else ".figure")]
    originals = figures.original_hashes
    targets = {n: [Path(f"{base}.{f}") for f in formats] for n, base in zip(chosen, bases)}
    for files in targets.values():   # before anything is written: not into a project, and never over one of its original images
        for dest in files:
            refuse_unless_writable(dest, path, originals, makes_folder=all_figures)

    gui()
    from .core import render
    from .core.model import sround
    made = []   # every file is made before the first is written: a figure too large to make leaves nothing behind
    for n in chosen:
        try:
            fig = stacked_figure(figures.package(n), gel_n, about(n))
            if fig.strict_problem:
                raise CommandError(f"The gels that keep their original pixels must be stored the same way, but {fig.strict_problem}. "
                                   "Turn it off for a gel (edit --strict off --gel N) to export it.")
            for line in fig.changed_warnings():   # the figure still goes ahead; its note starts with these lines too
                say(about(n) + line)
            lay = fig.layout
            requested = None if native_only else asked if asked is not None else fig.project.style.export_dpi
            dpi = render.resample_dpi(requested, lay)
            if dpi is not None and any(f in ("png", "tiff", "tif") for f in formats):
                say(f"{about(n)}PNG/TIFF at {int(dpi)} dpi: the gel is resampled (native is {int(sround(render.native_dpi(lay)))} dpi)")
            with render.figure_memory():
                gel = fig.gel
                info = fig.info()
                raster_info = fig.info(dpi)
                for f, dest in zip(formats, targets[n]):
                    if f == "pdf":
                        data = render.pdf(lay, gel, info)
                    elif f == "svg":
                        data = render.svg(lay, gel, info).encode("utf-8")
                    else:
                        data = render.raster_data(lay, gel, "png" if f == "png" else "tiff", raster_info, dpi)
                    made.append((dest, data))
        except (CommandError, ImageError) as e:
            raise CommandError(about(n) + str(e)) from None
    if all_figures:
        made[0][0].parent.mkdir(parents=True, exist_ok=True)
    for dest, data in made:
        write_atomically(dest, data)
        print(os.path.abspath(dest))
    return 0


def parse_name(text: str) -> tuple[str, float, str]:
    """TEXT@Y[:marker], split at the last @ so a name may contain one."""
    at = text.rfind("@")
    if at < 0:
        raise CommandError("--name wants TEXT@Y")
    rest = [t for t in text[at + 1:].split(":") if t]
    if not rest:
        raise CommandError("--name wants TEXT@Y")
    y = number(rest[0], "--name wants TEXT@Y")
    marker = rest[1].lower() if len(rest) > 1 else "arrow"
    if marker not in MARKERS:
        raise CommandError(f"--name: the marker is arrow, tick, bracket or none, not {rest[1]}")
    return text[:at], y, marker


def no_such_system(preset, key: str) -> CommandError:
    return CommandError(f"{preset.name} has no gel system matching {key}: " + "; ".join(s.name for s in preset.systems))


def cmd_edit(a: Args) -> int:
    arrangement_text = a.option("--arrangement")
    dividers = a.option("--dividers")
    auto_lanes = a.option("--auto-lanes")
    labels = a.option("--labels")
    row_name = a.option("--row-name")
    preset_id = a.option("--preset")
    system_key = a.option("--system")
    ticks = a.option("--ticks")
    find_ladder_text = a.option("--find-ladder")
    title = a.option("--title")
    crop = a.option("--crop")
    strict = a.option("--strict")
    scheme_from = a.option("--scheme-from")
    rotate = a.option("--rotate")
    fill = a.option("--fill")
    names = a.options("--name")
    measure_texts = a.options("--measure")
    box_texts = a.options("--box")
    clear_boxes = a.flag("--clear-boxes")
    box_background_text = a.option("--box-background")
    box_border_text = a.option("--box-border")
    measurements_out = a.option("--measurements")
    turn_text = a.option("--turn")
    flip_text = a.option("--flip")
    add_gels = a.options("--add-gel")
    overlay_text = a.option("--add-overlay")
    remove_text = a.option("--remove-gel")
    order_text = a.option("--order")
    gel_text = a.option("--gel")
    rows_text = a.option("--rows")
    shift_text = a.option("--shift")
    scale_text = a.option("--scale")
    align = a.option("--align")
    own_text = a.option("--own-ladder")
    file_names_text = a.option("--file-names")
    separator = a.option("--separator")
    separator_width_text = a.option("--separator-width")
    loading = a.option("--loading-control")
    linked_text = a.option("--linked")
    same_scan_text = a.option("--same-scan-as")
    figure_text = a.option("--figure")
    figure_name = a.option("--figure-name")
    add_figure = a.option("--add-figure")
    remove_figure = a.option("--remove-figure")
    figure_order = a.option("--figure-order")
    channels = a.option("--channels")
    group_angle_text = a.option("--group-angle")
    angle_text = a.option("--label-angle")
    with_positions = a.flag("--with-positions")
    snap = not a.flag("--no-snap")
    path = Path(a.file("PROJECT"))
    if dividers is not None and auto_lanes is not None:
        raise UsageError("--dividers and --auto-lanes don't go together: give the positions or the number of lanes")
    if with_positions and scheme_from is None:
        raise UsageError("--with-positions goes with --scheme-from")
    edits_figure = any(v is not None for v in (
        arrangement_text, dividers, auto_lanes, labels, row_name, angle_text, group_angle_text, preset_id, system_key, ticks, find_ladder_text,
        box_background_text, box_border_text, title, crop, strict, separator, separator_width_text, scheme_from, rotate, fill, remove_text,
        order_text, overlay_text, turn_text, flip_text, rows_text, shift_text, scale_text, align, own_text, file_names_text, linked_text,
        same_scan_text, loading)) or bool(names) or bool(add_gels) or bool(measure_texts) or bool(box_texts) or clear_boxes
    # adding, removing and ordering figures each go on their own: the other options are for one figure
    alone = [v for v in (add_figure, remove_figure, figure_order) if v is not None]
    if len(alone) > 1 or (alone and (edits_figure or measurements_out is not None or figure_text is not None)) \
            or (figure_name is not None and (remove_figure is not None or figure_order is not None)):
        raise UsageError("--add-figure, --remove-figure and --figure-order each go on their own "
                         "(--add-figure with --figure-name and --channels)")
    if channels is not None and add_figure is None:
        raise UsageError("--channels goes with --add-figure (or with new)")
    figure_n = whole(figure_text, "--figure wants a figure number (1 is the first)") if figure_text is not None else 1
    if add_figure is not None:
        return edit_add_figure(path, Path(add_figure), figure_name, licor_channels(channels))
    if remove_figure is not None:
        return edit_remove_figure(path, whole(remove_figure, "--remove-figure wants a figure number (1 is the first)"))
    if figure_order is not None:
        return edit_figure_order(path, [whole(t.strip(), "--figure-order wants figure numbers, e.g. 2,1,3")
                                        for t in figure_order.split(",") if t.strip()])

    from .core import detect, edit_notes, ladders, links, ops, strips as stacked
    from .core.edit_notes import inline
    from .core.figures import FigureSet
    from .core.image import ImageError, SourceImage, WorkingImage
    from .core.model import (BOX_BACKGROUNDS, FLIPS, SIDE_SCALES, GelProject, Ladder, PixelRect, Sane, clean_figure_name, clean_text,
                             flip_mirrors, format_size, parse_separator, sround)
    from .core.overlay import OverlayError
    from .core.package import delete_removed_copy, names_in
    from .core.scheme import LabelScheme

    # every value is checked before anything changes, so a mistake leaves the project as it was
    strict_on = on_off("--strict", strict)
    own_on = on_off("--own-ladder", own_text)
    linked_on = on_off("--linked", linked_text)
    same_scan = None
    if same_scan_text is not None and same_scan_text.lower() != "none":
        same_scan = whole(same_scan_text, "--same-scan-as wants a gel number (counted from the top) or none")
    file_names = on_off("--file-names", file_names_text)
    if separator is not None:
        colour = parse_separator(separator)
        if colour is None:
            raise CommandError("--separator wants black, white or a color like #ff3300")
        separator = colour
    separator_width = None
    if separator_width_text is not None:
        separator_width = number(separator_width_text, "--separator-width wants points from 0.25 to 10, e.g. --separator-width 2")
        if not GelProject.SEPARATOR_WIDTHS[0] <= separator_width <= GelProject.SEPARATOR_WIDTHS[1]:
            raise CommandError("--separator-width wants points from 0.25 to 10, e.g. --separator-width 2")
    group_angle = None
    if group_angle_text is not None:
        group_angle = number(group_angle_text, "--group-angle wants an angle in degrees, e.g. --group-angle 45")
        if not math.isfinite(group_angle):
            raise CommandError("--group-angle wants an angle in degrees, e.g. --group-angle 45")
    label_angle = None
    if angle_text is not None:
        label_angle = number(angle_text, "--label-angle wants an angle in degrees, e.g. --label-angle 45")
        if not math.isfinite(label_angle):
            raise CommandError("--label-angle wants an angle in degrees, e.g. --label-angle 45")
    degrees = None
    if rotate is not None:
        degrees = number(rotate, "--rotate wants degrees, e.g. --rotate -2.4")
        if abs(degrees) > 180:
            raise CommandError("--rotate wants degrees from -180 to 180, e.g. --rotate -2.4")
    fill = fill.lower() if fill is not None else None
    if fill is not None and fill not in ("background", "white"):
        level = number(fill, "--fill wants background, white or 0-255") if fill else -1
        if not 0 <= level <= 255:
            raise CommandError("--fill wants background, white or 0-255")
    lane_count = None
    if auto_lanes is not None:
        lane_count = whole(auto_lanes, "--auto-lanes wants the number of lanes")
        if not 2 <= lane_count <= Sane.lanes:
            raise CommandError(f"--auto-lanes wants 2 to {Sane.lanes} lanes")
    box = None
    crop = "fit" if crop is not None and crop.lower() == "fit" else crop
    if crop is not None and crop != "fit":
        box = numbers(crop, "--crop wants X0,Y0,X1,Y1 or fit")
        if len(box) != 4:
            raise CommandError("--crop wants X0,Y0,X1,Y1 or fit")
    xs = numbers(dividers, "--dividers wants x positions like 95,165,240") if dividers is not None else None
    same = edit_notes.same_dividers(xs) if xs is not None else None
    if same:
        raise CommandError("--dividers: " + inline(same))
    ys = numbers(ticks, "--ticks wants rows like 60,110,170") if ticks is not None else []
    find_lane = None
    if find_ladder_text is not None:
        t = find_ladder_text.strip()
        if not t.isascii() or not t.isdigit() or int(t) < 1:
            raise CommandError("--find-ladder wants a lane number, e.g. --find-ladder 1")
        find_lane = int(t)
    preset = None
    if preset_id is not None:
        preset = ladders.find(preset_id) if preset_id.strip() else None
        if preset is None:
            raise CommandError(f"unknown preset {preset_id}; see `gelscribe presets`")
    system = None
    if preset is not None and system_key is not None:
        system = preset.system(system_key)
        if system is None:
            raise no_such_system(preset, system_key)
    marks = [parse_name(n) for n in names]

    def numbers_and_name(text: str, count: int, message: str) -> tuple[list[float], Optional[str]]:
        """"1,2[,3,4][:NAME]" as its numbers and the name after the first colon, if any."""
        head, colon, name = text.partition(":")
        v = numbers(head, message)
        if len(v) != count:
            raise CommandError(message)
        return v, (name if colon else None)

    measure_points = [numbers_and_name(t, 2, "--measure wants a point X,Y, with a name if you like: --measure 640,412:P1")
                      for t in measure_texts]
    own_boxes = [numbers_and_name(t, 4, "--box wants X0,Y0,X1,Y1, with a name if you like: --box 600,400,680,430:P1")
                 for t in box_texts]
    box_background = None
    if box_background_text is not None:
        box_background = "above_below" if box_background_text == "above-below" else box_background_text
        if box_background not in BOX_BACKGROUNDS:
            raise CommandError("--box-background wants border, above-below or none")
    box_border = None
    if box_border_text is not None:
        box_border = whole(box_border_text, "--box-border wants a width in pixels, 1 to 20")
        if not 1 <= box_border <= 20:
            raise CommandError("--box-border wants a width in pixels, 1 to 20")
    quarter = None
    if turn_text is not None:
        d = whole(turn_text, "--turn wants 90, 180 or 270")
        if d not in (90, 180, 270):
            raise CommandError("--turn wants 90, 180 or 270")
        quarter = d // 90
    flip_to = None
    if flip_text is not None:
        flip_to = flip_text.lower()
        if flip_to not in FLIPS:
            raise CommandError("--flip wants none, horizontal, vertical or both")
    overlay_pair = None
    if overlay_text is not None:
        message = "--add-overlay wants two gel numbers, red then green, e.g. --add-overlay 1,2"
        overlay_pair = [whole(t, message) for t in overlay_text.split(",")]
        if len(overlay_pair) != 2:
            raise CommandError(message)
    remove_n = whole(remove_text, "--remove-gel wants a gel number (1 is the top one)") if remove_text is not None else None
    gel_n = whole(gel_text, "--gel wants a gel number (1 is the top one)") if gel_text is not None else None
    for n, option in ((remove_n, "--remove-gel"), (gel_n, "--gel")):
        if n is not None and n < 1:
            raise CommandError(f"{option} wants a gel number (1 is the top one)")
    order = None
    if order_text is not None:
        order = [whole(t.strip(), "--order wants gel numbers, e.g. 2,1") for t in order_text.split(",") if t.strip()]
    rows = None
    if rows_text is not None:
        rows = numbers(rows_text, "--rows wants Y0,Y1")
        if len(rows) != 2:
            raise CommandError("--rows wants Y0,Y1")
    shift = None
    if shift_text is not None:
        shift = number(shift_text, "--shift wants pixels")
        if abs(shift) > Sane.coordinate:
            raise CommandError("--shift wants pixels")
    stretch = None
    if scale_text is not None:
        stretch = number(scale_text, "--scale wants a number from 0.5 to 2, e.g. 1.02 (side by side 0.01 to 100)")
        if not SIDE_SCALES[0] <= stretch <= SIDE_SCALES[1]:
            raise CommandError("--scale wants a number from 0.5 to 2, e.g. 1.02 (side by side 0.01 to 100)")
    arrangement = None
    if arrangement_text is not None:
        arrangement = {"top-to-bottom": "top_to_bottom", "side-by-side": "side_by_side"}.get(arrangement_text.lower())
        if arrangement is None:
            raise CommandError("--arrangement wants top-to-bottom or side-by-side")
    if align is not None:
        if align.lower() != "auto":
            raise CommandError("--align wants auto")
        align = "auto"   # in any letter case
    new_gels = []
    for f in add_gels:
        if not Path(f).is_file():
            raise CommandError(f"{f}: no such image")
        new_gels.append(Path(f))
    if scheme_from is not None:
        need(Path(scheme_from), "project")

    # --- the project
    need(path, "project")
    folder = project_folder(path)
    if (new_gels or overlay_pair is not None) and not is_package(path):
        raise CommandError("Gels can only be added to a .gelscribe project.")
    changed = edits_figure or figure_name is not None
    with (HeldProject(path) if changed else contextlib.nullcontext()) as held:
        figures = FigureSet.read(path)
        originals = figures.original_hashes
        if not figures.has(figure_n):
            raise CommandError(figures.no_figure_message(figure_n))
        pkg = figures.package(figure_n)
        p = pkg.project
        taken = names_in(folder) if folder is not None else []
        for f in new_gels:   # under names that clash with nothing in the project or its folder, whatever the letter case
            data = f.read_bytes()
            try:
                pkg.add_strip(data, f.name, taken)
            except ImageError as e:
                raise CommandError(f"{f}: {e}") from None
            taken.append(p.strips[-1].image)
            say_opening_notes(data, f.name)
        if overlay_pair is not None:   # after --add-gel, so a gel added in the same command can be one of the two
            stack = p.stack_order
            for n in overlay_pair:
                if n < 1 or n > len(stack):
                    raise CommandError(f"there's no gel {n}: the figure has {len(stack)}")
            try:
                k = pkg.add_overlay(stack[overlay_pair[0] - 1], stack[overlay_pair[1] - 1], taken)
            except OverlayError as e:
                raise CommandError(str(e)) from None
            taken.append(p.strips[-1].image)
            say(f"gel {p.position_of(k) + 1}: {p.strips[k - 1].image}, gel {overlay_pair[0]} in red and gel {overlay_pair[1]} in green")
            say_overlay_notes(p, k)

        def follow_links(before, acting: Optional[int]) -> None:
            """Linked gels made like the one that changed since before (acting: the gel the options act on); a change that would rotate
            linked gels when one keeps its original pixels fails, and nothing is written."""
            try:
                links.adopt(p, links.following_links(p, before, acting, pkg.file_size))
            except links.LinkError as e:
                raise CommandError(str(e)) from None

        if arrangement is not None:
            before = p.copy()
            ops.set_arrangement(p, arrangement)
            follow_links(before, None)

        def gel(n: int) -> Optional[int]:
            """Gel n, counted from the top, as its number in strips; None = the gel with the lanes."""
            order_now = p.stack_order
            if not 1 <= n <= len(order_now):
                raise CommandError(f"there's no gel {n}: the figure has {len(order_now)}")
            return order_now[n - 1]

        removed = None
        if remove_n is not None:
            k = gel(remove_n)
            if k is None:
                raise CommandError(f"gel {remove_n} has the lanes every gel uses, so it can't be taken out")
            removed = pkg.remove_strip(k)   # the name of its copy to delete from the folder, if nothing else uses it
        if order is not None:
            n = len(p.stack_order)
            if len(order) != n or set(order) != set(range(1, n + 1)):
                raise CommandError(f"--order wants each gel number from 1 to {n} once, top first")
            ops.reorder(p, [i - 1 for i in order])
        strip = gel(gel_n) if gel_n is not None else None
        if crop == "fit" and gel_n is not None and strip is not None:
            raise CommandError(f"--crop fit is for the gel with the lanes; give gel {gel_n} its crop as X0,Y0,X1,Y1")
        if rows is not None or stretch is not None or align is not None:
            if gel_n is None:
                raise CommandError("--rows, --scale and --align are for one of the stacked gels: say which with --gel N")
            if strip is None:
                raise CommandError(f"gel {gel_n} has the lanes, so it isn't lined up with anything; crop it with --crop, "
                                   "or move it with --shift")
        if (xs is not None or lane_count is not None) and strip is not None and not p.is_side_by_side:
            owner = p.position_of(None) + 1
            if align is None:   # with --align the lanes are the ones gel N is lined up with
                raise CommandError(f"gel {gel_n} has no lanes of its own: stacked gels all use the lanes of gel {owner}. "
                                   "Leave --gel out to place those")
            say(f"the lanes were placed on gel {owner}, whose lanes every stacked gel uses")
        # linking first, so the options below act on gels that are already linked (or not)
        if linked_on is not None:
            if gel_n is None:
                raise CommandError("--linked is for an overlay gel: say which with --gel N")
            if strip is None or p.strips[strip - 1].overlay is None:
                raise CommandError(links.not_overlay_message(gel_n))
            before = p.copy()
            p.strips[strip - 1].overlay.linked = linked_on
            follow_links(before, strip)
        if same_scan_text is not None:
            if gel_n is None:
                raise CommandError("--same-scan-as is for one gel: say which with --gel N")
            other_gel = gel(same_scan) if same_scan is not None else None
            try:
                links.set_same_scan(pkg, strip, (other_gel,) if same_scan is not None else None)
            except (ValueError, links.LinkError) as e:
                raise CommandError(str(e)) from None
            if same_scan is not None:
                # which way it copied: the gel with the lanes (else the higher one) is the reference, whichever gel --gel names
                say(f"gel {gel_n} is the same scan as gel {same_scan}: crop, rotation, ladder ticks and lanes are shared. "
                    + links.same_scan_copy_note(p, strip, other_gel))
            else:
                say(f"gel {gel_n} is no longer linked as the same scan")
        before_edits = p.copy()

        # Sizes are the turned images' (a quarter turn swaps them), never the file's own. A gel's picture is asked for only by the
        # options that need it, so one gel that can't be read stops those ("Gel N's image (file) can't be read."), not a --title
        sources: dict = {}

        def source(k: Optional[int]) -> SourceImage:
            if k not in sources:
                try:
                    sources[k] = SourceImage((pkg.image_data if k is None else pkg.strip_data(k)) or b"")
                except ImageError:
                    name = p.image if k is None else p.strips[k - 1].image
                    raise CommandError(f"Gel {p.position_of(k) + 1}'s image ({name}) can't be read.") from None
            return sources[k]

        def gel_size(k: Optional[int]) -> tuple[int, int]:
            """Gel k's working image size (None = the gel with the lanes), after its quarter turns; it has to be readable."""
            size = pkg.file_size(k)
            if size is None:
                size = (source(k).width, source(k).height)
            return working_size(size, p.turn if k is None else p.strips[k - 1].turn)

        def all_sizes() -> list:
            return [gel_size(k) for k in range(1, len(p.strips) + 1)]

        def working(k: Optional[int]) -> WorkingImage:
            """Gel k as its turn and rotation are now."""
            return WorkingImage(source(k), p if k is None else p.strip_project(k))

        def dark_of(k: Optional[int]):
            return working(k).darkness((p.display if k is None else p.strips[k - 1].display).bands_dark)

        if quarter:
            before = p.copy()
            ops.turn(p, strip, quarter, *gel_size(strip))

            def placed(q) -> list:   # a quarter turn makes the lanes run the other way, so what was placed on the gel is gone
                s = q.strips[strip - 1] if strip is not None else None
                cropped = q.crop is not None if s is None else any(v is not None for v in (s.top, s.bottom, s.left, s.right))
                own_lanes = strip is None or q.is_side_by_side
                return [int(cropped), len(q.lanes_of(strip).dividers) if own_lanes else 0,
                        sum(b.strip == strip for b in q.ladder.bands) if q.ladder else 0,
                        sum(n.strip == strip for n in q.annotations), sum(b.strip == strip for b in q.measure.boxes)]
            gone = []
            for was, now, word in zip(placed(before), placed(p), ("crop", "lane divider", "tick", "band name", "box")):
                if was > now:
                    n = was - now
                    gone.append("the crop" if word == "crop" else f"1 {word}" if n == 1 else f"{n} {word}{'es' if word == 'box' else 's'}")
            if gone:
                them = "it" if len(gone) == 1 and not gone[0].endswith("s") else "them"
                listed = gone[0] if len(gone) == 1 else " and ".join(gone) if len(gone) == 2 else ", ".join(gone[:-1]) + ", and " + gone[-1]
                warn(f"the quarter turn cleared {listed} of this gel; place {them} again")
        if flip_to is not None:   # after the turn, as shown: one mirror per axis that has to change
            now = p.strips[strip - 1].flip if strip is not None else p.flip
            want_lr, want_tb = flip_mirrors(flip_to)
            now_lr, now_tb = flip_mirrors(now)
            for left_right, differs in ((True, now_lr != want_lr), (False, now_tb != want_tb)):
                if differs:
                    ops.flip(p, strip, left_right, *gel_size(strip))
        # side by side, gels arrive sized and placed: all of them when the arrangement was just chosen, else the ones just added
        # (--shift, --scale and --align below still have the last word)
        if p.is_side_by_side and (arrangement is not None or new_gels):
            added = {f.name for f in new_gels}
            mc = p.effective_crop(*gel_size(None))
            for k in range(1, len(p.strips) + 1):
                if arrangement is not None or p.strips[k - 1].image in added:
                    note = ops.align_vertically(p, k, (mc.y0, mc.y1), gel_size(k)[1]) or ""
                    say(f"gel {p.position_of(k) + 1}: {note}")

        if separator is not None:
            p.separator = separator
        if separator_width is not None:
            p.separator_width = separator_width
        # Strict first: what rotation, scaling and fill may do depends on it, whatever order they were typed in. With --gel N it's that
        # gel's own setting (the gel with the lanes' when N is that gel)
        if strict_on is not None:
            why = links.strict_problem(p, strip) if strict_on else None
            if why:   # linked with rotated gels: it would change nothing
                raise CommandError(why)
            ops.set_strict(p, strict_on, *gel_size(None), all_sizes(), strip)
        if file_names is not None:
            p.export_file_names = file_names
        if degrees is not None:
            why = links.rotation_problem(p, strip) if degrees != 0 else None
            if why:   # linked gels turn together, which a gel that keeps its original pixels can't
                raise CommandError(why)
            if p.is_strict(strip):
                raise CommandError("--rotate needs --strict off" + ("" if strip is None else f" for this gel (--strict off --gel {gel_n})")
                                   + " (rotating resamples the gel)")
            if strip is not None:
                ops.set_strip_rotation(p, strip, degrees, *gel_size(strip))
            else:
                ops.set_rotation(p, degrees, *gel_size(None))
        if strip is not None:
            s = p.strips[strip - 1]
            if box is not None:   # gel N's own crop: its columns and rows, in its own pixels (--rows below can still set the rows)
                gw, gh = gel_size(strip)
                if not ops.set_strip_crop(p, strip, box[0], box[1], box[2], box[3], gw, gh):
                    raise CommandError(ops.crop_message(gw, gh))
                note = edit_notes.checked_crop(PixelRect(*box), gw, gh)[1]
                if note:
                    warn(inline(note))
            if rows is not None:
                height = gel_size(strip)[1]
                if not ops.set_strip_rows(p, strip, rows[0], rows[1], height):
                    raise CommandError(ops.rows_message(height))
                if min(rows) < 0 or max(rows) > height:
                    warn(f"the rows reached past the gel, which is {height} px tall, so they were cut to it")
            if shift is not None:
                s.shift = shift   # its place in the figure
            if stretch is not None:
                if p.is_strict(strip) and stretch != 1:
                    raise CommandError(f"--scale needs --strict off for this gel (--strict off --gel {gel_n}): stretching resamples the gel")
                if not p.is_side_by_side and not 0.5 <= stretch <= 2:
                    raise CommandError("--scale wants a number from 0.5 to 2, e.g. 1.02")
                s.scale = stretch
        if shift is not None and strip is None:
            if p.is_side_by_side:
                raise CommandError(f"gel {gel_n if gel_n is not None else 1} has the lanes the other gels are placed against, so it stays "
                                   "put; give --shift a --gel N for another gel")
            p.main_shift = float(sround(shift))   # the gel with the lanes, whole pixels
        if fill is not None:
            if fill in ("background", "white"):
                p.fill_mode = fill
            else:
                p.fill_mode, p.fill_value = "custom", float(fill) / 255
        if scheme_from is not None:
            other = read_project(Path(scheme_from))
            note = edit_notes.carried_note(LabelScheme.of(other.project, with_positions).apply(p, *gel_size(None)))
            if note:
                warn(note)
        if box is not None and strip is None:
            p_crop, note = edit_notes.checked_crop(PixelRect(*box), *gel_size(None))
            if p_crop is None:
                raise CommandError(note)
            if note:
                warn(inline(note))
            p.crop = p_crop
        # side by side every gel has its own lanes: --gel N says whose (in that gel's own pixels); otherwise they are the lanes gel's
        lane_gel = strip if p.is_side_by_side else None
        if xs is not None:
            lw, lh = gel_size(lane_gel)
            if any(not 0 <= x <= lw for x in xs):
                raise CommandError(f"--dividers wants positions inside the gel, from 0 to {lw}")
            ops.set_dividers(p, xs, lw, lh, lane_gel)
        elif lane_count is not None:
            def look(k: Optional[int]) -> Optional[WorkingImage]:
                try:
                    return working(k)
                except CommandError:
                    if k == lane_gel:
                        raise
                    return None   # another channel that can't be read only isn't looked at
            fit = ops.find_lanes(p, look, lane_count, lane_gel)
            ops.place_dividers(p, fit, *gel_size(lane_gel), lane_gel)
            if len(fit.centers) < 2:
                warn(f"couldn't find {lane_count} lanes; place them with --dividers")
        if labels is not None:
            for text in ops.apply_quick_labels(p, labels, group_row_name=row_name).warnings:
                warn(text)
            if p.lane_count == 0:
                warn("there are no lanes yet, so the labels don't show; place the lanes with --dividers or --auto-lanes")
        elif row_name is not None:
            groups = [r for r in p.rows if r.type == "groups"]
            if not groups:
                raise CommandError("--row-name needs a row of group labels; type them with --labels")
            groups[0].name = row_name or None   # the row nearest the lanes, as --labels names it
        if label_angle is not None and not ops.set_label_angle(p, label_angle):   # after --scheme-from and --labels
            warn("there are no lane labels yet, so the angle wasn't stored; type them with --labels")
        if group_angle is not None:
            group_rows = [i for i, r in enumerate(p.rows) if r.type == "groups"]
            for i in group_rows:
                ops.set_row_angle(p, i, group_angle)
            if not group_rows:
                warn("there are no group labels yet, so the angle wasn't stored; type them with --labels")

        if align is not None and p.is_side_by_side:   # vertical: the ladder bands both gels have, else the tops
            mc = p.effective_crop(*gel_size(None))
            note = ops.align_vertically(p, strip, (mc.y0, mc.y1), gel_size(strip)[1]) or ""
            s = p.strips[strip - 1]
            say(f"gel {gel_n}: shift {format_size(s.shift)} px, scale {format_size(s.scale)} (vertical). {note}")
        elif align is not None:
            s = p.strips[strip - 1]
            if len(p.lanes.centers) < 2:
                raise CommandError(f"couldn't line gel {gel_n} up: place the lane dividers first, then try again")
            r, hint = stacked.align_gel(p, strip, working(strip))
            if r.alignment is None:
                raise CommandError(r.message(gel_n, p.is_strict(strip)) or f"couldn't line gel {gel_n} up")   # the Mac's words
            ops.align_strip(p, strip, r.alignment.shift, r.alignment.scale)   # the fit is to the lanes wherever gel 1 sits
            say(f"gel {gel_n}: shift {format_size(s.shift)} px, scale {format_size(r.alignment.scale)}; "
                f"the worst lane is {format_size(r.alignment.worst)} px off")
            if hint:
                say(hint)
        if own_on is not None:
            ops.set_own_ladder(p, strip, own_on)

        def in_gel(y: float, option: str) -> float:
            """The row for a tick or name on the gel --gel names: an error outside its image, and moved to the nearest row the
            figure shows (with a warning) when a crop or its rows leave that out."""
            gw, gh = gel_size(strip)
            if not 0 <= y <= gh:
                raise CommandError(f"{option} wants rows inside the gel, from 0 to {gh}")
            z = p.clamp_y(y, strip, gw, gh)
            if abs(z - y) > 0.5:
                warn(f"row {format_size(sround(y))} is outside what the figure shows of the gel; moved to {format_size(sround(z))}")
            return z

        if ys:
            wanted = [in_gel(y, "--ticks") for y in ys]
            gw, gh = gel_size(strip)
            lane = p.ladder.lane if p.ladder else 1
            can_snap = snap and (p.ladder_lane_x(strip, lane) is not None if p.is_side_by_side else 1 <= lane <= len(p.lanes.centers))
            if snap and not can_snap:
                warn("no lanes yet, so the ticks weren't snapped to bands")
            dark = dark_of(strip) if can_snap else None
            line = ops.lane_line(p, strip, lane, gw, gh) if can_snap else None
            c = p.effective_crop(*gel_size(None))
            shown = p.figure_rows(strip, gw, gh)
            # --ticks sets this gel's ticks: the ones it had go first (other gels keep theirs), so the new ones neither sit next to them
            # nor take their sizes from further down the list
            if p.ladder is not None:
                p.ladder.bands = [b for b in p.ladder.bands if b.strip != strip]
            for y in sorted(wanted):   # top down, so each takes the next size from the ladder's list
                if line is not None:   # that gel's ladder lane, where it is at this row; only a band the figure shows
                    found = detect.snap_band(dark, line.x + line.lean * y, y, line.width, rows=shown)
                    y = found if found is not None else y
                y = p.clamp_y(y, strip, gw, gh)
                size = ops.suggested_size(p, y, None, strip) if preset is None else None   # --preset sizes them all below
                ops.add_tick(p, y, size, True, lane, (c.x0 + c.x1) / 2, strip)
        if clear_boxes:
            p.measure.boxes = []
        if box_background is not None:
            p.measure.background = box_background
        if box_border is not None:
            p.measure.border = box_border
        if own_boxes:
            gw, gh = gel_size(strip)
            for v, name in own_boxes:
                asked = PixelRect(*v)
                if edit_notes.is_outside(asked, gw, gh):
                    raise CommandError(edit_notes.outside_message("--box", asked, gw, gh))
                if ops.add_box(p, asked, strip, name, None, gw, gh) is None:
                    raise CommandError(f"--box {','.join(format_size(x) for x in v)} isn't a box inside the gel ({gw}×{gh})")
                note = edit_notes.clipped("the box", asked, p.measure.boxes[-1].rect, gw, gh)
                if note:
                    warn(note)
        if measure_points:
            dark = dark_of(strip)
            for v, name in measure_points:
                if ops.add_box_at_band(p, dark, v[0], v[1], strip, name) is None:
                    warn(f"no band found at {format_size(v[0])},{format_size(v[1])}; give it a box with --box")
        if loading is not None:
            none = loading.lower() == "none"
            if not none and not any(b.name == loading for b in p.measure.boxes):
                raise CommandError(f"--loading-control: no box is named {loading}. Name the control's boxes with --measure X,Y:NAME "
                                   "or --box X0,Y0,X1,Y1:NAME")
            for b in p.measure.boxes:
                b.is_loading = not none and b.name == loading
        # the ladder's list first, so --find-ladder in the same command can tell from its sizes which band is missing
        if preset is not None:
            if system is not None:
                if p.ladder is None:
                    p.ladder = Ladder()   # before any tick, so the system isn't lost
                p.ladder.system = system.name
            ops.apply_preset(p, preset)
        elif system_key is not None:   # another gel system for the preset the project already has
            current = ladders.find_by_display_name(p.ladder.name) if p.ladder else None
            if current is None:
                raise CommandError("--system goes with --preset (this project has no ladder preset yet)")
            system = current.system(system_key)
            if system is None:
                raise no_such_system(current, system_key)
            ops.apply_system(p, current, system)
        if find_lane is not None:
            c = p.effective_crop(*gel_size(None))
            sizes = ops.ladder_sizes(p, None)
            r = ops.find_ladder_bands(p, dark_of(strip), strip, find_lane, sizes, p.figure_rows(strip, *gel_size(strip)),
                                      (c.x0 + c.x1) / 2, reassign=preset is not None)
            if r is None:
                raise CommandError(f"--find-ladder: there is no lane {find_lane} on that gel yet. "
                                   "Place the lanes first (--dividers or --auto-lanes)")
            text = r.summary(len(sizes))
            if r.assigned:
                text += " The sizes are guesses: check them."
            if r.added > 0 and not sizes:
                text += " They have no sizes: the ladder has no size list yet, so choose one with --preset."
            say(text)
        elif ys or preset is not None or system_key is not None:   # (--find-ladder says so itself)
            every = preset is not None or system_key is not None
            bare = edit_notes.ticks_without_size(p, edit_notes.EVERY_GEL if every else strip)
            if bare:
                warn(bare)
        for text, y, marker in marks:
            ops.add_annotation(p, text, in_gel(y, "--name"), marker, strip=strip)
        if title is not None:
            p.title = clean_text(title) or None
        if figure_name is not None:
            p.figure_name = clean_figure_name(figure_name)
        if crop == "fit":
            missing = edit_notes.fit_problem(p)
            if missing:
                warn(inline(missing))
            p.crop = ops.suggest_crop(p, *gel_size(None))
        follow_links(before_edits, strip)   # what was done to one linked gel goes to the others
        p.sanitize()   # as when the project is opened: text without control characters, numbers in their ranges
        try:   # (a main image whose size can't be read has nothing to sync to; no option that needs it got this far without it)
            p.sync_lane_centers(*gel_size(None))
        except CommandError:
            pass

        if measurements_out is not None and measurements_out != "-":   # before the project is saved: a wrong path changes nothing
            refuse_unless_writable(Path(measurements_out), path, originals | figures.original_hashes)
        if changed:
            held.fail_if_changed()
            if folder is not None:
                figures.replace(figure_n, pkg)
                figures.write(folder)
                # the copy GelScribe made of a gel that was taken out (the original file elsewhere is untouched; in any folder but a
                # .gelscribe one the images are the user's own)
                if removed:
                    delete_removed_copy(removed, folder)
            else:   # a bare JSON config next to its image
                write_atomically(path, (p.dumps() + "\n").encode("utf-8"))
    if measurements_out is not None:
        # every gel with a box, read once; one that can't be read is reported after the others are written
        pictures, unreadable = {}, {}
        for k in {b.strip for b in p.measure.boxes}:
            try:
                pictures[k] = working(k)
            except CommandError as e:
                unreadable[k] = str(e)
        table = ops.measure_all(p, pictures.get)
        text = ops.measurements_csv(table, p)
        if measurements_out == "-":
            sys.stdout.write(text)
        else:
            write_atomically(Path(measurements_out), text.encode("utf-8"))
        for note in ops.loading_notes(p, table):
            warn(note)
        saturated = sum(1 for r in table if r.saturated > 0)
        if saturated:
            warn(f"{saturated} box{' has' if saturated == 1 else 'es have'} saturated pixels: the signal there is too small")
        if unreadable:
            left = sum(b.strip in unreadable for b in p.measure.boxes)
            raise CommandError(" ".join(unreadable[k] for k in sorted(unreadable, key=lambda k: k or 0))
                               + f" {left} box{' is' if left == 1 else 'es are'} missing from the table.")
        if measurements_out == "-":
            return 0   # the table is the output
    ladder_ticks = len(p.ladder.bands) if p.ladder else 0
    print(f"{plural(p.lane_count, 'lane')}, {plural(ladder_ticks, 'tick')}, {plural(len(p.annotations), 'name')}"
          + (f", {plural(len(p.strips) + 1, 'gel')}" if p.strips else ""))
    return 0


def edit_add_figure(path: Path, image: Path, name: Optional[str], channels: Optional[str]) -> int:
    """edit P --add-figure IMAGE: a new figure at the end, made from IMAGE as new makes a project."""
    from .core.figures import FigureSet
    from .core.licor_zip import LicorZipError, is_zip_data
    from .core.overlay import OverlayError
    from .core.package import GelPackage
    need(image, "image")
    need(path, "project")
    if not is_package(path):
        raise CommandError("Figures can only be added to a .gelscribe project.")
    with HeldProject(path) as held:
        figures = FigureSet.read(path)
        data = image.read_bytes()
        zipped = is_zip_data(data)
        if zipped:
            try:
                made = GelPackage.create_from_licor_zip(data, image.name, channels or "both")
            except (LicorZipError, OverlayError) as e:
                raise CommandError(str(e)) from None
        else:
            if channels is not None:
                raise CommandError("--channels is only for a LI-COR zip.")
            made = GelPackage.create(data, image.name)
        n = figures.add_figure(made, name)
        held.fail_if_changed()
        figures.write(held.path)
    print(f"figure {n}: {figures.name(n)}")
    if not zipped:
        say_opening_notes(data, image.name)
    say_overlay_notes(made.project)
    return 0


def edit_remove_figure(path: Path, n: int) -> int:
    """edit P --remove-figure N: its images go too, unless another figure uses them (only inside a .gelscribe package)."""
    from .core.figures import FigureError, FigureSet
    from .core.package import delete_removed_copy
    need(path, "project")
    with HeldProject(path) as held:
        figures = FigureSet.read(path)
        name = figures.name(n) if figures.has(n) else ""
        try:
            gone = figures.remove_figure(n)
        except FigureError as e:
            raise CommandError(str(e)) from None
        held.fail_if_changed()
        figures.write(held.path)
        for image in gone:
            delete_removed_copy(image, held.path)
    print(f"removed figure {n}: {name}")
    return 0


def edit_figure_order(path: Path, order: list) -> int:
    """edit P --figure-order 2,1,3."""
    from .core.figures import FigureSet
    need(path, "project")
    with HeldProject(path) as held:
        figures = FigureSet.read(path)
        m = figures.count
        if sorted(order) != list(range(1, m + 1)):
            raise CommandError(f"--figure-order wants each figure number from 1 to {m} once, first first")
        if m > 1:
            figures.reorder(order)
            held.fail_if_changed()
            figures.write(held.path)
    for i, name in enumerate(figures.names):
        print(f"{i + 1}\t{name}")
    return 0


def cmd_figures(a: Args) -> int:
    from .core.figures import FigureSet
    path = Path(a.file("PROJECT"))
    need(path, "project")
    figures = FigureSet.read(path)
    for i, p in enumerate(figures.figures):
        top = p.stack_order[0]
        print(f"{i + 1}\t{figures.name(i + 1)}\t{plural(len(p.strips) + 1, 'gel')}\t{p.image if top is None else p.strips[top - 1].image}")
    return 0


def cmd_detect(a: Args) -> int:
    from .core import detect, ops
    from .core.image import SourceImage, WorkingImage
    from .core.model import GelProject, Sane
    lanes_text = a.option("--lanes")
    target = a.file("IMAGE")
    count = None
    if lanes_text is not None:
        count = whole(lanes_text, "--lanes wants the number of lanes")
        if not 2 <= count <= Sane.lanes:
            raise CommandError(f"--lanes wants 2 to {Sane.lanes} lanes")
    path = Path(target)
    if not path.exists():
        raise CommandError(f"{path}: no such file")
    data = read_project(path).image_data if project_folder(path) is not None else path.read_bytes()
    src = SourceImage(data)
    work = WorkingImage(src, GelProject(image=path.name))
    dark = work.darkness(ops.bands_look_dark(work))   # the bands as the picture shows them, dark on light or light on dark
    fit = ops.find_lanes(GelProject(image=path.name), lambda _: work, count)
    found = detect.bands(dark, fit.centers[0], fit.width) if fit.centers else []
    out = {"image": target, "width": work.width, "height": work.height, "pitch": num(fit.pitch),
           "lane_width": num(fit.width), "lane_centers": [num(c) for c in fit.centers],
           "lane1_bands": [{"y": num(b.y), "fwhm": num(b.fwhm), "prominence": num(b.prominence)} for b in found]}
    print(json.dumps(out, indent=2, sort_keys=True, ensure_ascii=False))
    return 0


def cmd_presets(a: Args) -> int:
    from .core import ladders
    from .core.model import format_size
    a.nothing_else()
    for p in ladders.all_presets():
        print(f"{p.id}\t{p.display_name}\t{p.unit}\t{' '.join(format_size(s) for s in p.sizes)}")
        for s in p.systems:
            print(f"  {s.id}\t{s.name}\t{' '.join(format_size(v) for v in s.sizes)}")
    return 0


def cmd_verify(a: Args) -> int:
    from .core.figures import FigureSet
    from .core.image import ImageError, SourceImage
    path = Path(a.file("PROJECT"))
    need(path, "project")
    figures = FigureSet.read(path)
    changed = []
    for n in range(1, figures.count + 1):   # with several figures every line says which figure it is about
        about = f"figure {n}: " if figures.count > 1 else ""
        pkg = figures.package(n)
        p = pkg.project
        gels = [(None, p.image, pkg.image_intact, pkg.image_data)]
        gels += [(i + 1, s.image, pkg.strip_intact(i + 1), pkg.strip_data(i + 1)) for i, s in enumerate(p.strips)]
        for k, name, _, data in gels:   # every gel must open
            try:
                SourceImage(data or b"")
            except ImageError:
                raise CommandError(f"{about}Gel {p.position_of(k) + 1}'s image ({name}) can't be read.") from None
        for _, name, intact, _ in gels:
            if intact is None:
                print(f"{about}no hash recorded for {name}")
            elif intact:
                print(f"{about}intact: {name} matches its recorded SHA-256")
            else:
                changed.append(f"{name} (figure {n})" if figures.count > 1 else name)
        for k in range(1, len(p.strips) + 1):   # a gel GelScribe made itself says what from
            line = p.overlay_sentence(k)
            if line:
                print(about + line)
    if changed:
        raise CommandError(f"CHANGED: {', '.join(changed)} no longer match{'es' if len(changed) == 1 else ''} the recorded SHA-256")
    return 0


RUN = {"new": cmd_new, "edit": cmd_edit, "render": cmd_render, "detect": cmd_detect, "presets": cmd_presets,
       "verify": cmd_verify, "figures": cmd_figures}


def main(argv: Optional[list[str]] = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    for stream in (sys.stdout, sys.stderr):   # a name the console can't show comes out escaped, not as a crash
        try:
            stream.reconfigure(errors="backslashreplace")
        except (AttributeError, ValueError):
            pass
    if not argv:
        sys.stderr.write(USAGE)
        return 2
    cmd = argv[0]
    if cmd in HELP:
        sys.stdout.write(USAGE)
        return 0
    if cmd in ("--version", "version", "-v"):
        print(f"gelscribe {__version__}")
        return 0
    if cmd not in RUN:
        sys.stderr.write(f"gelscribe: unknown command {cmd}\n{SEE_HELP}")
        return 2
    from .core.image import ImageError
    from .core.package import ProjectError
    from .core.project_lock import LockError
    try:
        return RUN[cmd](Args(argv[1:]))
    except UsageError as e:
        sys.stderr.write(f"gelscribe: {e}\n{SEE_HELP}")
        return 2
    except (CommandError, ImageError, ProjectError, LockError) as e:
        say(f"gelscribe: {e}")
        return 1
    except OSError as e:
        say(f"gelscribe: {e.filename + ': ' if e.filename else ''}{e.strerror or e}")
        return 1
    except KeyboardInterrupt:
        return 130
    except (MemoryError, ValueError, ArithmeticError) as e:   # something the checks above didn't foresee: a line, not a traceback
        if os.environ.get("GELSCRIBE_DEBUG"):
            traceback.print_exc()
        say(f"gelscribe: {type(e).__name__}: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
