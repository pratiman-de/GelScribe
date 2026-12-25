"""Every figure of a .gelscribe project, in order, and the images they use. Each figure is a GelProject of its own (its gels, lanes,
labels, ladder, names, boxes and export settings); nothing is shared but the project folder, which holds one copy of each image
whichever figures use it.

On disk, a project with one figure is project.json and its images, as it always was. With more, figure N is figure-N.json and
figures.json lists the files in order: {"figures": ["figure-1.json", "figure-2.json"]}. There is no project.json then, on purpose:
GelScribe 0.1.2 reads nothing else, so it refuses the project instead of showing figure 1 and losing the others when it saves. Where
there is a list, it alone says what the figures are. The same layout as the Mac app's (Figures.swift)."""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import re
import shutil
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

from .model import GelProject, clean_figure_name
from .package import (INDEX_FILE, PROJECT_FILE, GelPackage, ProjectError, exact_file, figure_number, image_names, is_plain_name,
                      is_reserved_name, name_key, names_in, read_json, refuse_bad_names)

LAST_FIGURE_MESSAGE = "a project needs at least one figure"
NOT_A_FIGURE_MESSAGE = "The clipboard doesn't hold a GelScribe figure."


class FigureError(Exception):
    """Why a figure can't be found, taken out or pasted, said as it is."""


def default_name(n: int) -> str:
    return f"Figure {n}"


def title_name(p: GelProject) -> Optional[str]:
    """A figure's title as a name: its first line, trimmed; None when it has no title."""
    lines = [x for x in (p.title or "").splitlines() if x]
    return (lines[0].strip(" \t") or None) if lines else None


def _file_name(n: int, count: int) -> str:
    return PROJECT_FILE if count == 1 else f"figure-{n}.json"


def _dumps(d) -> bytes:
    return (json.dumps(d, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


@dataclass
class FigureSet:
    #: the figures in order; figure N is figures[N - 1]
    figures: list
    #: every image of the project by file name, byte for byte (one copy however many figures use it)
    images: dict = field(default_factory=dict)

    @staticmethod
    def of(pkg: GelPackage) -> "FigureSet":
        """A project with one figure: this package's."""
        s = FigureSet([pkg.project], {**pkg.strip_images, pkg.project.image: pkg.image_data})
        s.prune()
        return s

    def copy(self) -> "FigureSet":
        """The figures copied; the images' bytes are shared (they never change)."""
        return FigureSet([p.copy() for p in self.figures], dict(self.images))

    @property
    def count(self) -> int:
        return len(self.figures)

    def has(self, n: int) -> bool:
        return 1 <= n <= len(self.figures)

    def no_figure_message(self, n: int) -> str:
        return f"there is no figure {n} (the project has {self.count})"

    def name(self, n: int) -> str:
        """Figure n's name: its own, else its title (the first line), else "Figure N"."""
        p = self.figures[n - 1]
        return p.figure_name or title_name(p) or default_name(n)

    @property
    def names(self) -> list[str]:
        return [self.name(n + 1) for n in range(self.count)]

    @property
    def used_image_names(self) -> set:
        return {n for p in self.figures for n in image_names(p)}

    @property
    def original_hashes(self) -> set:
        """SHA-256 of every figure's original images, as recorded when each was added and as the project has them now. No export may
        replace a file with one of these."""
        out = {h for p in self.figures for h in [p.image_sha256, *(s.image_sha256 for s in p.strips)] if h}
        return out | {hashlib.sha256(d).hexdigest() for d in self.images.values()}

    def prune(self) -> None:
        """Drops the images no figure uses any more."""
        used = self.used_image_names
        self.images = {k: v for k, v in self.images.items() if k in used}

    # -- one figure as a package

    def package(self, n: int) -> GelPackage:
        """Figure n as a package of its own, to work on with everything that works on one figure; its other_images are those the other
        figures use. Put it back with replace."""
        p = self.figures[n - 1]
        others = {name for i, q in enumerate(self.figures) if i != n - 1 for name in image_names(q)}
        return GelPackage(p, self.images.get(p.image, b""), {s.image: self.images[s.image] for s in p.strips if s.image in self.images},
                          {k: self.images[k] for k in others if k in self.images})

    def replace(self, n: int, pkg: GelPackage) -> None:
        """Puts figure n back as pkg has it (its project and its images); images no figure uses any more go."""
        self.figures[n - 1] = pkg.project
        self.images[pkg.project.image] = pkg.image_data
        self.images.update(pkg.strip_images)
        self.prune()

    # -- figures

    def add_figure(self, pkg: GelPackage, name: Optional[str] = None) -> int:
        """Adds pkg (a one-figure package) as the last figure, named name (None: "Figure N"). An image with the same bytes as one
        another figure uses shares that file; one whose name is taken by another image gets a number (gel_1.png). Two gels of pkg with
        files of their own keep files of their own, even with the same bytes: a gel is found by its file's name, so one name for both
        would make them one gel. Returns the new figure's number."""
        project = pkg.project.copy()
        others = dict(self.images)   # what the other figures use
        free = set(others)   # of those, the ones no gel of this figure has taken yet
        taken = {name_key(k) for k in others}
        renamed: dict = {}
        for old in image_names(project):
            if old in renamed:
                continue
            data = pkg.image_data if old == project.image else pkg.strip_images.get(old)
            if data is None:
                continue
            new = old
            same = old if old in free and others[old] == data else next((k for k in sorted(free) if others[k] == data), None)
            if same is not None:
                new = same
                free.discard(same)
            elif name_key(old) in taken or is_reserved_name(old):
                stem, ext = Path(old).stem, Path(old).suffix
                k = 1
                while name_key(f"{stem}_{k}{ext}") in taken:
                    k += 1
                new = f"{stem}_{k}{ext}"
            renamed[old] = new
            taken.add(name_key(new))
            self.images[new] = data
        _rename_images(project, renamed)
        project.figure_name = clean_figure_name(name)
        self.figures.append(project)
        self.prune()
        return self.count

    def duplicate_figure(self, n: int) -> int:
        """A copy of figure n with its gels (the same image files), named "<name> copy", right after it. Returns its number."""
        copy = self.figures[n - 1].copy()
        copy.figure_name = clean_figure_name(f"{self.name(n)} copy")
        self._freeze_names(n + 1)   # the figures after it move down one
        self.figures.insert(n, copy)
        return n + 1

    def remove_figure(self, n: int) -> list[str]:
        """Takes figure n out; the last figure can't go. Returns the image files no figure uses any more (to delete from a project
        folder)."""
        if not self.has(n):
            raise FigureError(self.no_figure_message(n))
        if self.count < 2:
            raise FigureError(LAST_FIGURE_MESSAGE)
        before = self.used_image_names
        self._freeze_names(n + 1)
        del self.figures[n - 1]
        self.prune()
        return sorted(before - self.used_image_names)

    def move_figure(self, src: int, dst: int) -> None:
        """Moves figure src to place dst (both from 1)."""
        if self.has(src) and self.has(dst) and src != dst:
            order = [n for n in range(1, self.count + 1) if n != src]
            order.insert(dst - 1, src)
            self.reorder(order)

    def reorder(self, order: list[int]) -> None:
        """Puts the figures in this order: order lists every figure number once, the new first one first."""
        if sorted(order) != list(range(1, self.count + 1)):
            return
        for place, n in enumerate(order):   # a figure named for its number keeps the number it was named with
            p = self.figures[n - 1]
            if place + 1 != n and p.figure_name is None and title_name(p) is None:
                p.figure_name = default_name(n)
        self.figures = [self.figures[n - 1] for n in order]

    def rename(self, n: int, name: str) -> None:
        """Figure n's own name; empty means the default."""
        self.figures[n - 1].figure_name = clean_figure_name(name)

    def _freeze_names(self, n: int) -> None:
        """Default names of the figures from n on written down, before they move to other places."""
        for i, p in enumerate(self.figures):
            if i + 1 >= n and p.figure_name is None and title_name(p) is None:
                p.figure_name = default_name(i + 1)

    # -- reading

    @staticmethod
    def read(path: Path) -> "FigureSet":
        """A .gelscribe folder with all its figures, its project.json or figures.json, or a bare JSON config (one figure)."""
        path = Path(path)
        folder = path if path.is_dir() else path.parent if path.name in (PROJECT_FILE, INDEX_FILE) else None
        if folder is None or not os.path.lexists(folder / INDEX_FILE):
            return FigureSet.of(GelPackage.read(path))
        out = FigureSet([])
        for i, file in enumerate(_read_index(folder)):
            if name_key(file) == PROJECT_FILE:   # figure 1 as builds before this layout kept it
                if not (folder / PROJECT_FILE).is_file():
                    raise ProjectError(f"Not a GelScribe project: no {PROJECT_FILE}")
                pkg = GelPackage.read_file(folder, folder / PROJECT_FILE)
            else:
                f = exact_file(folder, file)
                if f is None:
                    raise ProjectError(f"Not a GelScribe project: the figure file {file} is missing from it")
                pkg = GelPackage.read_file(folder, f)
            out.figures.append(pkg.project)
            out.images.update(pkg.strip_images)
            out.images[pkg.project.image] = pkg.image_data
        return out

    # -- writing

    def json_files(self) -> dict:
        """The files besides the images, by name."""
        out = {_file_name(i + 1, self.count): (p.dumps() + "\n").encode("utf-8") for i, p in enumerate(self.figures)}
        if self.count > 1:
            out[INDEX_FILE] = _dumps({"figures": [_file_name(i + 1, self.count) for i in range(self.count)]})
        return out

    def write(self, folder: Path) -> None:
        """Writes the project into its folder (made if missing). Images are written only when the folder doesn't have them yet and never
        replace another file. Figure files an earlier, longer list named are deleted, and so is project.json once there are several
        figures: 0.1.2 would open it as the whole project.

        A write that fails leaves every file as it was. The new images and the figure files nothing lists yet come first, so one cut
        short (the program killed) leaves a project that opens. When several figures change at once their old files are kept beside them
        as .gelscribe-old-… until the last one is written."""
        folder = Path(folder)
        if self.count == 1 and not os.path.lexists(folder / INDEX_FILE):
            return self.package(1).write(folder)
        if folder.exists() and not folder.is_dir():
            raise ProjectError(f"a project with several figures needs a .gelscribe folder; {folder.name} is a file")
        present = {name_key(n): n for n in names_in(folder)}
        new_images = []
        for name in sorted(self.used_image_names):   # everything is checked before anything is written
            if not is_plain_name(name) or is_reserved_name(name):
                raise ProjectError(f"{name or 'An image'} can't be the name of an image in a project")
            data = self.images.get(name)
            if data is None:
                raise ProjectError(f"the image {name} is missing from the project")
            there = present.get(name_key(name))
            if there is None:
                new_images.append((name, data))
                present[name_key(name)] = name
            elif there != name:
                raise ProjectError(f"{there} in the project folder differs from {name} only in capital letters; "
                                   "add the gel under another name")
            elif not _same_bytes(folder / name, data):
                raise ProjectError(f"{name} in the project is a different image; add the gel under another name")
        files = self.json_files()
        order = [_file_name(i + 1, self.count) for i in range(self.count)] + ([INDEX_FILE] if self.count > 1 else [])
        todo = [(n, files[n]) for n in order if not _same_bytes(folder / n, files[n])]
        listed = []
        if name_key(INDEX_FILE) in present:
            try:
                listed = _read_index(folder)
            except ProjectError:
                listed = []
        # what goes: the list, once there is one figure; project.json, once there are more; the files the last write listed that this one
        # doesn't (only names of figure files: nothing else is ever deleted)
        dropped = []
        for n in [INDEX_FILE, PROJECT_FILE, *listed]:
            if n not in files and is_reserved_name(n) and name_key(n) in present and n not in dropped:
                dropped.append(n)
        # a file nothing lists yet can be written before the ones that say what the project is
        live = {name_key(n) for n in (listed or [PROJECT_FILE])}
        todo.sort(key=lambda t: (t[0] == INDEX_FILE, name_key(t[0]) in live))
        _replace_files(folder, new_images, todo, dropped)

    # -- exporting every figure

    def export_stems(self, project_name: str) -> list[str]:
        """The file names (without extension) Export All Figures writes, one per figure: "<project> - <figure>", made safe for a file
        name. Two that would be the same get " (2)", " (3)", … after the later ones."""
        taken, out = set(), []
        for name in self.names:
            base = safe_file_name(f"{project_name} - {name}")
            stem, k = base, 2
            while name_key(stem) in taken:
                stem = f"{base} ({k})"
                k += 1
            taken.add(name_key(stem))
            out.append(stem)
        return out


def _rename_images(p: GelProject, names: dict) -> None:
    """Every file name in p changed as names says (the gels' images and the scans an overlay or a channel link names)."""
    def new(s):
        return names.get(s, s)
    p.image, p.same_scan_as = new(p.image), new(p.same_scan_as)
    for s in p.strips:
        s.image, s.same_scan_as = new(s.image), new(s.same_scan_as)
        if s.overlay is not None:
            s.overlay.red, s.overlay.green = new(s.overlay.red), new(s.overlay.green)


def _same_bytes(path: Path, data: bytes) -> bool:
    try:
        return path.stat().st_size == len(data) and path.read_bytes() == data
    except OSError:
        return False


def _read_index(folder: Path) -> list[str]:
    """The list of figure files, checked: figure-1.json first (or project.json, in the earlier layout), then plain file names."""
    bad = ProjectError(f"Not a GelScribe project: {INDEX_FILE} can't be read")
    try:
        d = read_json(folder / INDEX_FILE)
    except (OSError, ValueError, RecursionError) as e:
        raise bad from e
    files = d.get("figures") if isinstance(d, dict) else None
    if not isinstance(files, list) or not files or not all(isinstance(f, str) and is_plain_name(f) for f in files):
        raise bad
    keys = [name_key(f) for f in files]
    if not (keys[0] == PROJECT_FILE or figure_number(files[0]) == 1) or PROJECT_FILE in keys[1:] or len(set(keys)) != len(keys):
        raise bad
    return files


def json_on_disk(folder: Path) -> Optional[bytes]:
    """The JSON files as they are on disk now (the list and the figure files it names, or project.json where there is no list), to tell
    whether someone else changed the project. None when there is neither."""
    folder = Path(folder)
    if folder.is_file():   # a bare JSON config
        return folder.read_bytes()
    try:
        out = (folder / INDEX_FILE).read_bytes()
    except OSError:
        try:
            return (folder / PROJECT_FILE).read_bytes()
        except OSError:
            return None
    try:
        names = _read_index(folder)
    except ProjectError:
        names = []
    for n in names:
        out += n.encode("utf-8")
        try:
            out += (folder / n).read_bytes()
        except OSError:
            pass
    return out


def _replace_files(folder: Path, images: list, files: list, dropped: list) -> None:
    """Writes the new files beside the old ones, then puts them in place one by one, each in one step. The old files are kept until the
    last one is in place, so a failure is taken back by renaming."""
    is_new = not folder.exists()

    def new(n: str) -> Path:
        return folder / f".gelscribe-new-{n}"

    def old(n: str) -> Path:
        return folder / f".gelscribe-old-{n}"

    def clear() -> None:
        for n in [n for n, _ in files] + dropped:
            for f in (new(n), old(n)):
                try:
                    f.unlink()
                except OSError:
                    pass
    added: list = []
    done: list = []
    had: set = set()
    try:
        folder.mkdir(parents=True, exist_ok=True)
        clear()   # left by a write that was cut short
        for n, data in images:
            tmp = folder / (n + ".tmp")
            added.append(tmp)
            tmp.write_bytes(data)
            os.replace(tmp, folder / n)
            added[-1] = folder / n
        for n, data in files:
            new(n).write_bytes(data)
        for n in [n for n, _ in files] + dropped:
            if (folder / n).is_file():
                shutil.copy2(folder / n, old(n))
                had.add(n)
        for n, _ in files:
            os.replace(new(n), folder / n)
            done.append(n)
        for n in dropped:
            (folder / n).unlink()
            done.append(n)
    except BaseException:
        for n in reversed(done):
            try:
                if n in had:
                    os.replace(old(n), folder / n)
                else:
                    (folder / n).unlink()
            except OSError:
                pass
        for f in added:
            try:
                f.unlink()
            except OSError:
                pass
        clear()
        if is_new:
            try:
                folder.rmdir()
            except OSError:
                pass
        raise
    clear()


def safe_file_name(s: str) -> str:
    """A name made safe as a file name, on Windows too: no slashes, colons, control or other refused characters, no leading dot, no dot
    or space at the end, not empty."""
    out = re.sub(r"[/\\:]", "-", s)
    out = "".join(" " if ord(c) < 32 or 127 <= ord(c) < 160 else c for c in out)
    if os.name == "nt":
        out = re.sub(r'[<>"|?*]', "-", out)
    out = out.strip().lstrip(".").strip()[:200]
    if os.name == "nt":
        out = out.rstrip(". ")
    return out or "Figure"


# ---------------------------------------------------------------------------------------------------- the clipboard

#: clipboard type of a figure, the Mac app's name for it
CLIP_TYPE = "local.gelscribe.figure"
CLIP_MIME = "application/x-gelscribe-figure"


def clip_data(pkg: GelPackage, name: str) -> bytes:
    """pkg's figure with every image it uses, so it can be pasted into another project: a binary property list, the same as the Mac
    app's, of format (1), name, project (the figure's JSON) and images (file name to bytes, exactly as stored)."""
    images = {}
    for f in image_names(pkg.project):
        d = pkg.image_data if f == pkg.project.image else pkg.strip_images.get(f)
        if d is None:
            raise ProjectError(f"the image {f} is missing from the project")
        images[f] = bytes(d)
    return plistlib.dumps({"format": 1, "name": name, "project": pkg.project.dumps().encode("utf-8"), "images": images},
                          fmt=plistlib.FMT_BINARY)


def read_clip(data: bytes) -> tuple[GelPackage, str]:
    """The figure in data as a one-figure package, and the name it had. Raises FigureError for anything malformed."""
    try:
        d = plistlib.loads(bytes(data))
        if isinstance(d["format"], bool) or d["format"] != 1:
            raise ValueError("another format")
        project = GelProject.from_json(json.loads(d["project"].decode("utf-8-sig")))
        refuse_bad_names(project)
        images = {f: bytes(d["images"][f]) for f in image_names(project)}
    except Exception as e:   # whatever is wrong with it
        raise FigureError(NOT_A_FIGURE_MESSAGE) from e
    pkg = GelPackage(project, images[project.image], {s.image: images[s.image] for s in project.strips})
    pkg.normalize()
    name = d.get("name")
    return pkg, name if isinstance(name, str) else project.figure_name or title_name(project) or default_name(1)
