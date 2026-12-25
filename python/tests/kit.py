"""What several test files share: made-up scans, and a folder to run the command line in. Every image is made here."""
import contextlib
import io
import json
import os
import zipfile
from pathlib import Path
from typing import NamedTuple

import numpy as np
import tifffile
from PIL import Image

from gelscribe import cli
from gelscribe.core.figures import FigureSet

LANES = [60 + 70 * i for i in range(8)]
DIVIDERS = "95,165,235,305,375,445,515"   # between LANES


def png(a, **options) -> bytes:
    out = io.BytesIO()
    Image.fromarray(a).save(out, "PNG", **options)
    return out.getvalue()


def tiff(a, **options) -> bytes:
    out = io.BytesIO()
    tifffile.imwrite(out, a, **{"photometric": "rgb" if a.ndim == 3 else "minisblack", **options})
    return out.getvalue()


def gel_pixels(width, height, lanes=(), rows=(), base=230.0, lean=0.0) -> np.ndarray:
    """Dark bands on light at `rows`, in lanes centred at `lanes`. lean: how far a lane moves right per row; each lane's bands then sit
    6 rows below the ones to its left."""
    yy, xx = np.mgrid[0:height, 0:width].astype(float)
    v = np.full((height, width), float(base))
    for i, c in enumerate(lanes):
        off = xx - c - lean * yy
        a = np.exp(-(off / 10) ** 2 / 2) * (np.abs(off) < 26)
        for r in rows:
            v -= 170 * a * np.exp(-((yy - r - (i * 6 if lean else 0)) / 4) ** 2 / 2)
    return np.clip(np.floor(v + 0.5), 0, 255).astype(np.uint8)


def gel_png(width, height, lanes=(), rows=(), base=230.0, noise=None) -> bytes:
    """gel_pixels as a PNG; noise: a seed for grain instead (so two pictures differ)."""
    a = gel_pixels(width, height, lanes, rows, base)
    if noise is not None:
        a = (base + np.random.default_rng(noise).integers(-20, 21, (height, width))).astype(np.uint8)
    return png(a)


def scan16(value, width=120, height=80) -> bytes:
    """A 16-bit gray PNG of value(x, y)."""
    yy, xx = np.mgrid[0:height, 0:width]
    return png(value(xx, yy).astype(np.uint16))


def color_png(width=120, height=80) -> bytes:
    return png(np.broadcast_to(np.array([204, 128, 77], np.uint8), (height, width, 3)).copy())


def raw_scan(top, width=48, height=32) -> bytes:
    """A LI-COR raw scan: whole counts as 16-bit floats, in tiles."""
    yy, xx = np.mgrid[0:height, 0:width]
    return tiff((3 + (xx * 7 + yy * 5) % top).astype(np.float16), tile=(16, 16))


def make_zip(entries) -> bytes:
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in entries:
            z.writestr(name, data)
    return out.getvalue()


def files(folder) -> dict:
    """The files of a folder by name."""
    return {p.name: p.read_bytes() for p in Path(folder).iterdir() if p.is_file()}


def put(content: dict, folder) -> Path:
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    for name, data in content.items():
        (folder / name).write_bytes(data)
    return folder


class Ran(NamedTuple):
    status: int
    out: str
    err: str


class Bench:
    """A folder with gel.png (620 x 160, eight lanes, bands at 60 and 110) and other.png (700 x 220, its lanes 37 px to the right, a
    band at 90), and the command line run in it."""

    def __init__(self, folder):
        self.dir = Path(folder)
        self.dir.mkdir(parents=True, exist_ok=True)
        self.file("gel.png").write_bytes(gel_png(620, 160, LANES, [60, 110]))
        self.file("other.png").write_bytes(gel_png(700, 220, [c + 37 for c in LANES], [90]))

    def file(self, name) -> Path:
        return self.dir / name

    def run(self, *args) -> Ran:
        out, err = io.StringIO(), io.StringIO()
        was = os.getcwd()
        os.chdir(self.dir)
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                status = cli.main([str(a) for a in args])
        finally:
            os.chdir(was)
        return Ran(status, out.getvalue(), err.getvalue())

    def ok(self, *args) -> Ran:
        """A command that is expected to work."""
        r = self.run(*args)
        assert r.status == 0, f"{args}: {r.err}"
        return r

    def json(self, name="P.gelscribe") -> dict:
        return json.loads(self.bytes(name))

    def bytes(self, name="P.gelscribe") -> bytes:
        return (self.file(name) / "project.json").read_bytes()

    def figures(self, name="P.gelscribe") -> FigureSet:
        return FigureSet.read(self.file(name))

    def project(self, name="P.gelscribe"):
        return self.figures(name).figures[0]

    def lanes(self):
        """P.gelscribe: gel.png with its eight lanes."""
        self.ok("new", "gel.png", "-o", "P.gelscribe")
        self.ok("edit", "P.gelscribe", "--dividers", DIVIDERS)

    def two_gels(self, name="P.gelscribe"):
        self.ok("new", "gel.png", "-o", name)
        self.ok("edit", name, "--add-gel", "other.png")


def ticks(p, g=None) -> list:
    """Gel g's ticks, top to bottom."""
    return sorted((b for b in (p.ladder.bands if p.ladder else []) if b.strip == g), key=lambda b: b.y)


def tick_ys(p, g=None) -> list:
    return [b.y for b in ticks(p, g)]


def why(call, *kinds) -> str:
    """What an operation that must fail says."""
    try:
        call()
    except (kinds or Exception) as e:
        return str(e)
    raise AssertionError("it was not refused")
