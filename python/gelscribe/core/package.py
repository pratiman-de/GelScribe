"""A .gelscribe project: a folder holding project.json and a byte-for-byte copy of the original image, and of each
stacked gel's image (the Mac app shows it as one file). Images are written once, when added, and never rewritten.

Names of image files inside a project are unique ignoring case (and the way an accent is composed), because Mac and
Windows disks treat names that differ only like that as one file: a second gel stored as blot.png next to Blot.png would
be the same file, and taking it out again would delete the first gel's image."""
from __future__ import annotations

import hashlib
import json
import os
import re
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Optional

from . import links, ops
from .image import (ImageError, SourceImage, WorkingImage, initial_display, orientation, page_count, pixel_size, start_inverted)
from .licor_zip import LicorScan, LicorZipError, is_zip_data, read_licor_zip
from .model import GelProject, GelStrip, flip_phrase

PROJECT_FILE = "project.json"
#: the list of figures of a project with several (see figures.py)
INDEX_FILE = "figures.json"
EXTENSION = ".gelscribe"
IMAGE_SUFFIXES = (".png", ".tif", ".tiff", ".jpg", ".jpeg", ".bmp", ".gif")


class ProjectError(Exception):
    pass


def is_project_path(p: Path) -> bool:
    p = Path(p)
    return p.name in (PROJECT_FILE, INDEX_FILE) or p.suffix.lower() == EXTENSION


def is_inside_project(path: Path, or_self: bool = False) -> bool:
    """Whether path is inside a project (some folder above it is a .gelscribe one), or with or_self is one itself. Links count both
    as they are written and where they lead."""
    def check(p: Path) -> bool:
        return any(q.suffix.lower() == EXTENSION for q in ([p, *p.parents] if or_self else p.parents))
    path = Path(path)
    return check(Path(os.path.abspath(path))) or check(Path(os.path.realpath(path)))


def delete_removed_copy(name: str, folder: Path) -> bool:
    """Deletes the image copy of a gel that was taken out (GelPackage.remove_strip says its name) from the package at folder: never
    anywhere else, and never anything but a plain file name directly inside the package. The name that counts is where the path really
    leads, so a link named .gelscribe that leads to a plain folder doesn't count. True if it was deleted."""
    real = Path(os.path.realpath(folder))
    if not (is_gelscribe_folder(real) and real.is_dir() and is_plain_name(name)) or is_reserved_name(name):
        return False
    try:
        (real / name).unlink()
        return True
    except OSError:
        return False


def is_image_path(p: Path) -> bool:
    return Path(p).suffix.lower() in IMAGE_SUFFIXES


def is_gelscribe_folder(folder: Path) -> bool:
    """Whether this is a .gelscribe package (the extension in any letter case), whose image copies GelScribe made
    itself. In any other folder that holds a project.json the images are the user's own: nothing in it is ever deleted."""
    return Path(folder).suffix.lower() == EXTENSION


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def name_key(name: str) -> str:
    """What file names inside a project are compared by: two names with the same key are one file on a Mac or PC."""
    return unicodedata.normalize("NFC", name).casefold()


def figure_number(file: str) -> Optional[int]:
    """N for a file named figure-N.json (N 1 or more, in any letter case), else None."""
    m = re.fullmatch(r"figure-([0-9]+)\.json", name_key(file))
    return int(m.group(1)) if m and int(m.group(1)) >= 1 else None


def is_reserved_name(name: str) -> bool:
    """Names an image can't have in a project: its own JSON files."""
    return name_key(name) in (PROJECT_FILE, INDEX_FILE) or figure_number(name) is not None


def image_names(p: GelProject) -> list[str]:
    """The files a figure's gels use: the gel with the lanes first, then the others in strips order."""
    return [p.image] + [s.image for s in p.strips]


def read_json(path: Path):
    """A JSON file as every project file is read: UTF-8 text (with or without a byte order mark)."""
    return json.loads(Path(path).read_text(encoding="utf-8-sig"))


def refuse_bad_names(p: GelProject) -> None:
    if not p.image:
        raise ProjectError("Not a GelScribe project: it names no image")
    for n in image_names(p):
        if not is_plain_name(n):
            raise ProjectError(f"Not a GelScribe project: {n or 'an image'} isn't a plain file name; "
                               "a project's images sit in its folder")
        if is_reserved_name(n):
            raise ProjectError(f"Not a GelScribe project: an image can't be named {n}, which is one of the project's own files")


def opening_notes(data: bytes) -> list[str]:
    """What to say when an image is opened or added, from its file alone: that its orientation tag was followed, and that only the
    first of its pages was read. Empty for most files."""
    out = []
    turn, flip = orientation(data)
    if turn or flip != "none":
        how = ", ".join(x for x in (f"turned {turn * 90}°" if turn else "", flip_phrase(flip)) if x)
        out.append(f"Shown {how}, as the file's orientation tag asks. Its pixels are unchanged; use Turn and Flip to change it.")
    pages = page_count(data)
    if pages > 1:
        out.append(f"This file holds {pages} images (pages). Only the first was read.")
    return out


def is_plain_name(name: str) -> bool:
    """A bare file name, which can only mean a file inside the project folder (never one somewhere else)."""
    return bool(name) and name not in (".", "..") and not any(c in name for c in "/\\\0")


def uses_image(project: GelProject, name: str) -> bool:
    """Whether the main image or any stacked gel is stored under this name (ignoring case)."""
    k = name_key(name)
    return name_key(project.image) == k or any(name_key(s.image) == k for s in project.strips)


def names_in(folder: Path) -> list[str]:
    """The file names already in a project folder (none if it isn't there yet), to keep new gels from clashing with them."""
    try:
        return [f.name for f in Path(folder).iterdir()]
    except OSError:
        return []


def exact_file(folder: Path, name: str) -> Optional[Path]:
    """The file in folder named exactly name: letter case counts (an accent composed either way doesn't). A disk that
    ignores case would hand folder / name the file blot.PNG for Blot.png, and the project would save as if it were fine;
    the Mac refuses it, so this does too."""
    key = unicodedata.normalize("NFC", name)
    for f in names_in(folder):
        if unicodedata.normalize("NFC", f) == key:
            return Path(folder) / f if (Path(folder) / f).is_file() else None
    return None


def _missing(folder: Path, name: str, what: str) -> ProjectError:
    like = [f for f in names_in(folder) if name_key(f) == name_key(name)]
    hint = f" (the folder has {like[0]}; names must match exactly, capital letters included)" if like else ""
    return ProjectError(f"Not a GelScribe project: the {what} {name} is missing from it{hint}")


def _unused_name(name: str, taken_keys: set) -> str:
    """name, or stem_1.ext, stem_2.ext … when its key is taken."""
    if name_key(name) not in taken_keys:
        return name
    stem, ext = Path(name).stem, Path(name).suffix
    n = 1
    while name_key(f"{stem}_{n}{ext}") in taken_keys:
        n += 1
    return f"{stem}_{n}{ext}"


def _has_content(path: Path, data: bytes) -> bool:
    try:
        return path.stat().st_size == len(data) and path.read_bytes() == data
    except OSError:
        return False


@dataclass
class GelPackage:
    project: GelProject
    image_data: bytes
    #: the stacked gels' images by file name (GelStrip.image), byte-for-byte
    strip_images: dict = field(default_factory=dict)
    #: the images the project's other figures use, by file name (see figures.FigureSet.package). The project has one folder for all of
    #: them, so a new gel can't take one of these names, a new gel with the same bytes as one of them shares its file, and taking a
    #: gel out never deletes a file another figure still uses. Empty for a project with one figure
    other_images: dict = field(default_factory=dict)

    def file_size(self, gel: Optional[int]) -> Optional[tuple[int, int]]:
        """A gel's image size as stored in its file (None = the gel with the lanes), read from the file's header."""
        data = self.image_data if gel is None else self.strip_data(gel)
        return pixel_size(data) if data else None

    def strip_data(self, k: int) -> Optional[bytes]:
        """Gel k's image bytes (its number in project.strips)."""
        if not 1 <= k <= len(self.project.strips):
            return None
        return self.strip_images.get(self.project.strips[k - 1].image)

    def add_strip(self, data: bytes, image_name: str, taken: Iterable[str] = (), strict: Optional[bool] = False,
                  invert_raw: bool = False) -> int:
        """Adds another gel at the bottom of the stack: its image copied in byte-for-byte under a name of its own,
        lined up at first with no shift. taken: other names to keep clear of, such as the files already in the project
        folder. strict: its own Keep original pixels setting, which is off for a new gel so that Auto-align can stretch it
        into line (None: the same as the gel with the lanes). invert_raw: a LI-COR raw scan starts shown inverted. A file that is
        the other LI-COR channel of a gel already there (X_700, X_800, gray, the same pixel size) is linked to it as the same scan.
        Returns its number in strips."""
        source = SourceImage(data)   # refuses non-images up front
        name = Path(image_name).name
        if not name or is_reserved_name(name):
            name = "gel.png"
        keys = {name_key(n) for n in [PROJECT_FILE, *image_names(self.project), *self.other_images, *taken]}
        # the same scan already in another figure: one file for both (within a figure each gel keeps a file of its own)
        shared = next((n for n in sorted(self.other_images) if self.other_images[n] == data and not uses_image(self.project, n)), None)
        name = shared if shared is not None else _unused_name(name, keys)
        strip = GelStrip(image=name, image_sha256=_sha(data), strict=strict)
        strip.turn, strip.flip = orientation(data)   # as other programs show it
        strip.display.bands_dark = self.project.display.bands_dark   # the same kind of scan: bands the same way round
        self.project.strips.append(strip)
        k = len(self.project.strips)
        strip.display = initial_display(WorkingImage(source, self.project.strip_project(k)))
        strip.display.bands_dark = self.project.display.bands_dark
        if invert_raw:
            start_inverted(strip.display, source)
        self.strip_images[name] = bytes(data)
        links.link_other_channel(self, k)
        return k

    def add_overlay(self, red: Optional[int], green: Optional[int], taken: Iterable[str] = ()) -> int:
        """Adds a colour gel made from two gray gels (None = the gel with the lanes, k = strip k): red's levels in red, green's
        in green, lined up with red. See overlay.add_overlay. Returns its number in strips."""
        from . import overlay
        return overlay.add_overlay(self, red, green, taken)

    def remove_strip(self, k: int) -> Optional[str]:
        """Takes gel k out, with its ticks and names (ops.remove_strip). Returns the name of its copy to delete from the
        project folder, or None when nothing should be deleted: another gel (or the main image) is stored under that
        name, ignoring case. The original file the gel came from is never touched."""
        if not 1 <= k <= len(self.project.strips):
            return None
        name = self.project.strips[k - 1].image
        ops.remove_strip(self.project, k)
        if all(s.image != name for s in self.project.strips):
            self.strip_images.pop(name, None)
        if uses_image(self.project, name) or any(name_key(n) == name_key(name) for n in self.other_images):
            return None
        return name if is_plain_name(name) and not is_reserved_name(name) else None

    def strip_intact(self, k: int) -> Optional[bool]:
        """Like image_intact, for gel k."""
        if not 1 <= k <= len(self.project.strips) or self.project.strips[k - 1].image_sha256 is None:
            return None
        d = self.strip_data(k)
        return d is not None and _sha(d) == self.project.strips[k - 1].image_sha256

    @staticmethod
    def create(image_data: bytes, image_name: str, invert_raw: bool = False) -> "GelPackage":
        """A new, empty project around an image. Nothing is detected: the user places lanes and bands. invert_raw: a LI-COR raw scan
        starts shown inverted (image.start_inverted)."""
        source = SourceImage(image_data)   # refuses non-images up front
        name = Path(image_name).name
        if not name or is_reserved_name(name):
            name = "image" + (Path(image_name).suffix or ".png")
        project = GelProject(image=name, image_sha256=hashlib.sha256(image_data).hexdigest(), title=Path(name).stem)
        project.turn, project.flip = orientation(image_data)   # as other programs show it; lossless
        # like ImageJ, open 16-bit scans with a usable contrast (screen only while Strict is on)
        project.display = initial_display(WorkingImage(source, project))
        if invert_raw:
            start_inverted(project.display, source)
        return GelPackage(project, image_data)

    @staticmethod
    def create_from(path: Path, licor: bool = False, invert_raw: bool = False) -> "GelPackage":
        """A new project around an image file. licor: a LI-COR zip (by its first bytes) is accepted and gives one around its 700
        channel, or its 800 when that is all it holds (the app then offers the other channel)."""
        data = Path(path).read_bytes()
        if licor and is_zip_data(data):
            return GelPackage.create_from_licor_zip(data, Path(path).name, "first", invert_raw=invert_raw)
        return GelPackage.create(data, Path(path).name, invert_raw)

    @staticmethod
    def create_from_licor_zip(data: bytes, zip_name: str, channels: str = "both", overlay: bool = True,
                              invert_raw: bool = False) -> "GelPackage":
        """A new project from a LI-COR Image Studio export zip (see licor_zip). channels: "both" (the 700 as the first gel, the 800
        under it as gel 2 and their overlay, 700 red and 800 green, as gel 3; a zip with one channel makes just that gel), "700" or
        "800" (that channel alone; LicorZipError when the zip has none), "first" (the 700, else the 800, alone). overlay: False leaves
        the overlay out (the two channels are still linked as one scan); invert_raw as in create. The stored images
        are the entries' own bytes. All or nothing: anything that goes wrong raises and no project is made."""
        return GelPackage.create_from_licor_scan(read_licor_zip(data, zip_name), channels, overlay, invert_raw)

    @staticmethod
    def create_from_licor_scan(scan: LicorScan, channels: str = "both", overlay: bool = True, invert_raw: bool = False) -> "GelPackage":
        if channels not in ("both", "700", "800", "first"):
            raise ValueError("channels is both, 700, 800 or first")
        if channels in ("700", "800") and (scan.c700 if channels == "700" else scan.c800) is None:
            raise LicorZipError(f"This zip has no {channels} channel.")
        first = scan.c800 if channels == "800" or scan.c700 is None else scan.c700
        pkg = GelPackage.create(first[1], first[0], invert_raw)
        second = scan.c800 if first is scan.c700 else None
        if channels == "both" and second is not None:
            # directly under the first, with nothing to line up (one membrane): the same as the app's Add Both
            k = pkg.add_strip(second[1], second[0], invert_raw=invert_raw)
            if overlay:
                pkg.add_overlay(None, k)
        return pkg

    @staticmethod
    def read(path: Path) -> "GelPackage":
        """A .gelscribe folder, its project.json, or a bare JSON config whose image path is relative to it. Of a project with several
        figures the first, to look at, not to save: write refuses to put one figure where several are (figures.FigureSet edits them)."""
        path = Path(path)
        folder = path if path.is_dir() else path.parent if path.name in (PROJECT_FILE, INDEX_FILE) else None
        if folder is None:
            return GelPackage.read_file(path.parent, path)
        if os.path.lexists(folder / INDEX_FILE):
            from .figures import FigureSet   # (it uses this module)
            pkg = FigureSet.read(folder).package(1)
            pkg.other_images = {}
            return pkg
        if not (folder / PROJECT_FILE).is_file():
            raise ProjectError("Not a GelScribe project: no project.json")
        return GelPackage.read_file(folder, folder / PROJECT_FILE)

    @staticmethod
    def read_file(folder: Path, file: Path) -> "GelPackage":
        """The figure one JSON file holds, with its images from folder."""
        try:
            project = GelProject.from_json(read_json(file))
            refuse_bad_names(project)
            img = exact_file(folder, project.image)
            if img is None:
                raise _missing(folder, project.image, "image")
            return GelPackage(project, img.read_bytes(), GelPackage._strips_in(project, folder))
        except json.JSONDecodeError as e:
            raise ProjectError(f"Not a GelScribe project: {file.name} isn't valid JSON ({e.msg}, line {e.lineno})") from e
        except UnicodeDecodeError as e:
            raise ProjectError(f"Not a GelScribe project: {file.name} isn't a text file") from e
        except (ValueError, KeyError, TypeError, AttributeError, IndexError, RecursionError) as e:
            raise ProjectError(f"Not a GelScribe project: {e}") from e

    def normalize(self) -> None:
        """GelProject.normalize with the gels' sizes, read from the files' headers."""
        def size(k: Optional[int]) -> Optional[tuple[int, int]]:
            wh = self.file_size(k)
            turn = self.project.turn if k is None else self.project.strips[k - 1].turn
            return (wh[1], wh[0]) if wh is not None and turn % 2 else wh
        self.project.normalize(size(None), [size(i + 1) for i in range(len(self.project.strips))])

    @staticmethod
    def _strips_in(project: GelProject, folder: Path) -> dict:
        out = {}
        for s in project.strips:
            f = exact_file(folder, s.image)
            if f is None:
                raise _missing(folder, s.image, "gel image")
            out[s.image] = f.read_bytes()
        return out

    @staticmethod
    def project_folder(path: Path) -> Path:
        path = Path(path)
        return path.parent if path.name in (PROJECT_FILE, INDEX_FILE) else path

    def write(self, folder: Path) -> None:
        """Writes project.json atomically. An image is copied in only if the folder doesn't have it yet. Everything is
        checked before anything is written, and a failure part way leaves no image copies behind."""
        folder = Path(folder)
        p = self.project
        names = [p.image] + [s.image for s in p.strips]
        for n in names:
            if not is_plain_name(n):
                raise ProjectError(f"{n or 'An image'} isn't a plain file name; a project's images sit in its folder")
        keys = {name_key(PROJECT_FILE): PROJECT_FILE}
        for n in names:
            other = keys.setdefault(name_key(n), n)
            if other != n:
                raise ProjectError(f"{n} and {other} differ only in capital letters, so on a Mac or PC they are one file; "
                                   "remove one gel and add it again")
            if is_reserved_name(n):
                raise ProjectError(f"an image can't be named {n}, which is one of the project's own files")
        if folder.exists() and not folder.is_dir():
            raise ProjectError(f"{folder} is a file, not a project folder")
        if os.path.lexists(folder / INDEX_FILE):
            raise ProjectError(f"{folder.name} is a project with several figures; one figure can't be written over them")
        present = names_in(folder)
        todo: list[tuple[str, bytes]] = []
        for n, data in [(p.image, self.image_data)] + [(s.image, self.strip_images.get(s.image)) for s in p.strips]:
            if data is None or any(n == t for t, _ in todo):
                continue
            like = [f for f in present if name_key(f) == name_key(n)]
            if n in like or (like and (folder / n).exists()):
                # already there, and a disk that ignores case sees a differently capitalised name as this same file: it
                # must be this image, never a leftover of another one with the same name
                if not _has_content(folder / n, data):
                    raise ProjectError(f"{n} in the project is a different image; add the gel under another name")
            elif like:
                raise ProjectError(f"{like[0]} in the project folder differs from {n} only in capital letters; "
                                   "add the gel under another name")
            else:
                todo.append((n, data))
        made_folder = not folder.exists()
        created: list[Path] = []
        try:
            folder.mkdir(parents=True, exist_ok=True)
            for n, data in todo:
                tmp = folder / (n + ".tmp")
                tmp.write_bytes(data)
                os.replace(tmp, folder / n)
                created.append(folder / n)
            tmp = folder / (PROJECT_FILE + ".tmp")
            tmp.write_text(self.project.dumps() + "\n", encoding="utf-8")
            os.replace(tmp, folder / PROJECT_FILE)
        except BaseException:
            for f in [folder / (n + ".tmp") for n, _ in todo] + [folder / (PROJECT_FILE + ".tmp")] + created:
                try:
                    f.unlink()
                except OSError:
                    pass
            if made_folder:
                try:
                    folder.rmdir()
                except OSError:
                    pass
            raise

    @property
    def image_intact(self) -> Optional[bool]:
        """True when the image bytes still hash to what was recorded on import (None if nothing was recorded)."""
        if self.project.image_sha256 is None:
            return None
        return hashlib.sha256(self.image_data).hexdigest() == self.project.image_sha256


__all__ = ["GelPackage", "ProjectError", "ImageError", "PROJECT_FILE", "EXTENSION", "is_project_path", "is_image_path",
           "is_gelscribe_folder", "is_reserved_name", "opening_notes", "INDEX_FILE", "name_key", "is_plain_name", "uses_image", "names_in"]
