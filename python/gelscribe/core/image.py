"""Images: the original file exactly as imported (never modified), the float gray copy used for analysis and
display, and the pixels a figure carries.

`SourceImage.pixels` holds the original values in the original type (uint8/uint16/float32, gray or RGB), with
white-is-zero files turned the right way round (value' = max − value), exactly as the Mac app reads them. A Strict
figure carries these pixels, cropped only.
"""
from __future__ import annotations

import copy
import hashlib
import io
import math
import os
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from typing import Optional

import numpy as np
from scipy import ndimage

from .model import DisplaySettings, GelProject, PixelRect, ValueScale, flip_mirrors, sround
from .rgb_gray import gray_of


class ImageError(Exception):
    pass


# ---------------------------------------------------------------------------------------------------- decoding


def _imagej_range(description: Optional[str]) -> Optional[tuple[float, float]]:
    """"ImageJ=1.54p\\nmin=5.0\\nmax=503.0\\n…" → (5, 503)."""
    if not description or not description.startswith("ImageJ"):
        return None
    lo = hi = None
    for line in description.splitlines():
        k, _, v = line.partition("=")
        try:
            if k.strip() == "min":
                lo = float(v)
            elif k.strip() == "max":
                hi = float(v)
        except ValueError:
            pass
    return (lo, hi) if lo is not None and hi is not None and hi > lo else None


CMYK_MESSAGE = ("This image is in CMYK, a color format for printing, which GelScribe doesn't support. Convert it to "
                "RGB and open that.")


UNREADABLE = "The file could not be read as an image."
#: the biggest image that is opened: decoding takes many bytes per pixel, so a small file can hold more than the memory there is
MAX_PIXELS = 250_000_000
HEIC_MESSAGE = "HEIC images aren't supported in the Python version. Export the image as PNG or TIFF and open that."
_HEIC_BRANDS = (b"heic", b"heix", b"hevc", b"hevx", b"heim", b"heis", b"mif1", b"msf1")


def _is_heic(data: bytes) -> bool:
    """An ISO base media file whose major brand says HEIC/HEIF (the Mac app reads these, this version doesn't)."""
    return len(data) >= 12 and data[4:8] == b"ftyp" and data[8:12] in _HEIC_BRANDS


def _decode_tiff(data: bytes):
    import tifffile
    with tifffile.TiffFile(io.BytesIO(data)) as tf:
        page = tf.pages[0]
        arr = page.asarray()
        photometric = int(page.photometric)
        if photometric == 5:   # separated: CMYK, a printing format, refused rather than converted
            raise ImageError(CMYK_MESSAGE)
        desc = page.description or ""
        ij = tf.imagej_metadata or {}
        cmap = page.colormap
        planar = int(page.planarconfig) == 2
        samples = page.samplesperpixel
        icc = page.tags.get(34675)   # InterColorProfile
        icc = bytes(icc.value) if icc is not None else None
    if photometric == 3 and cmap is not None:   # palette: look the colours up, as 8-bit gray when they are all gray, else RGB
        table = (cmap >> 8).astype(np.uint8) if cmap.dtype == np.uint16 else cmap.astype(np.uint8)
        if (table[0] == table[1]).all() and (table[1] == table[2]).all():
            arr, photometric = table[0][arr], 1
        else:
            arr, photometric = np.stack([table[c][arr] for c in range(3)], axis=-1), 2
    if planar and arr.ndim == 3 and arr.shape[0] == samples:
        arr = np.moveaxis(arr, 0, -1)
    inverted = photometric == 0
    rng = None
    if "min" in ij and "max" in ij:
        try:
            lo, hi = float(ij["min"]), float(ij["max"])
            rng = (lo, hi) if hi > lo else None
        except (TypeError, ValueError):
            rng = None
    rng = rng or _imagej_range(desc)
    return arr, inverted, rng, icc


def _pil():
    """Pillow's Image without its own limit, a lower one that would call a large scan unreadable: MAX_PIXELS is checked instead."""
    from PIL import Image
    Image.MAX_IMAGE_PIXELS = None
    return Image


def _decode_pil(data: bytes):
    Image = _pil()
    im = Image.open(io.BytesIO(data))
    im.load()
    mode = im.mode
    if mode == "CMYK":
        raise ImageError(CMYK_MESSAGE)
    if mode == "1":
        im, mode = im.convert("L"), "L"
    if mode == "P":   # 8-bit gray when every colour of the palette is gray, else RGB
        pal = im.getpalette() or []
        gray = all(pal[i] == pal[i + 1] == pal[i + 2] for i in range(0, len(pal) - 2, 3))
        im = im.convert("L" if gray else "RGB")
        mode = im.mode
    if mode in ("LA", "La"):
        im, mode = im.getchannel(0), "L"
    if mode in ("RGBA", "RGBa", "RGBX", "CMYK", "YCbCr", "LAB", "HSV"):
        im, mode = im.convert("RGB"), "RGB"
    if mode in ("I;16", "I;16L", "I;16B", "I;16N"):
        arr = np.array(im, dtype=np.uint16)
    elif mode == "I":
        arr = np.array(im, dtype=np.int64)
        arr = arr.clip(0, 65535).astype(np.uint16) if arr.max() > 255 or arr.min() < 0 else arr.astype(np.uint8)
    elif mode == "F":
        arr = np.array(im, dtype=np.float32)
    elif mode in ("L", "RGB"):
        arr = np.array(im, dtype=np.uint8)
    else:
        arr = np.array(im.convert("RGB"), dtype=np.uint8)
    desc = im.info.get("Description") or im.info.get("description")
    icc = im.info.get("icc_profile")
    return arr, False, _imagej_range(desc if isinstance(desc, str) else None), icc if isinstance(icc, bytes) else None


def _is_png16_color(data: bytes) -> bool:
    """A PNG with 16 bits per channel and colour (or gray with transparency), which Pillow would reduce to 8 bits: read
    from its IHDR (bit depth at byte 24, colour type at 25; 2 = RGB, 4 = gray + alpha, 6 = RGBA)."""
    return data[:8] == b"\x89PNG\r\n\x1a\n" and data[12:16] == b"IHDR" and len(data) > 25 and data[24] == 16 and data[25] in (2, 4, 6)


def _decode_png16(data: bytes):
    """Such a PNG at its full 16 bits (imagecodecs; transparency is dropped, as for the 8-bit ones)."""
    import imagecodecs
    arr = imagecodecs.png_decode(data)
    try:
        icc = _pil().open(io.BytesIO(data)).info.get("icc_profile")   # known before the pixels are read
    except Exception:   # Pillow can refuse a very large image that was read fine
        icc = None
    return arr, False, None, icc if isinstance(icc, bytes) else None


def _normalise(arr: np.ndarray) -> np.ndarray:
    """Gray (h, w) or RGB (h, w, 3), in uint8, uint16 or float32."""
    if arr.ndim == 3 and arr.shape[-1] in (1, 2):   # gray, or gray + alpha
        arr = arr[..., 0]
    if arr.ndim == 3 and arr.shape[-1] >= 3:
        arr = arr[..., :3]
    if arr.ndim != 2 and not (arr.ndim == 3 and arr.shape[-1] == 3):
        raise ImageError("The image has an unsupported layout.")
    if arr.dtype == np.bool_:
        arr = arr.astype(np.uint8) * 255
    elif arr.dtype in (np.int8,):
        arr = (arr.astype(np.int16) + 128).astype(np.uint8)
    elif arr.dtype == np.int16:
        arr = (arr.astype(np.int32) + 32768).astype(np.uint16)   # signed 16-bit, as ImageJ shows it
    elif arr.dtype == np.float64:
        arr = arr.astype(np.float32)
    elif arr.dtype not in (np.uint8, np.uint16, np.float32):
        arr = arr.astype(np.float32)
    return np.ascontiguousarray(arr)


def _whole_numbers(arr: np.ndarray) -> Optional[np.ndarray]:
    """A gray 16- or 32-bit floating-point image in which every value is a whole number from 0 to 65535, as the 16-bit
    integer image of the same values, so nothing is converted. LI-COR's Image Studio writes its raw scans this way:
    counts stored as 16-bit floating-point numbers. A 16-bit float's +infinity, which that format uses for anything
    over its largest number (65504) and the scanner for a saturated pixel, becomes 65535, the top of the scale. None
    for any other image, which stays refused."""
    if arr.ndim != 2 or arr.dtype not in (np.float16, np.float32) or arr.size == 0:
        return None
    v = arr.astype(np.float64)
    if arr.dtype == np.float16:
        v[np.isposinf(v)] = 65535.0
    with np.errstate(invalid="ignore"):
        if not bool(((v >= 0) & (v <= 65535) & (v == np.floor(v))).all()):   # NaN fails the first test
            return None
    return v.astype(np.uint16)


def pixel_size(data: bytes) -> Optional[tuple[int, int]]:
    """A file's size in pixels, from its header without decoding the picture; None when it can't be read."""
    try:
        if data[:4] in (b"II*\x00", b"MM\x00*", b"II+\x00", b"MM\x00+"):
            import tifffile
            with tifffile.TiffFile(io.BytesIO(data)) as tf:
                return int(tf.pages[0].imagewidth), int(tf.pages[0].imagelength)
        with _pil().open(io.BytesIO(data)) as im:
            return im.size
    except Exception:   # anything the decoders can't read
        return None


#: an orientation tag as (quarter turns clockwise, then the flip as shown)
_ORIENTATIONS = {2: (0, "horizontal"), 3: (2, "none"), 4: (0, "vertical"), 5: (1, "horizontal"), 6: (1, "none"),
                 7: (1, "vertical"), 8: (3, "none")}


def orientation(data: bytes) -> tuple[int, str]:
    """The Turn and Flip that show the file's pixels the way its orientation tag asks (as other programs do), none when it has no such
    tag. The pixels themselves are always read as stored."""
    try:
        if data[:4] in (b"II*\x00", b"MM\x00*", b"II+\x00", b"MM\x00+"):
            import tifffile
            with tifffile.TiffFile(io.BytesIO(data)) as tf:
                tag = tf.pages[0].tags.get(274)
                value = int(tag.value) if tag is not None else 1
        else:
            with _pil().open(io.BytesIO(data)) as im:
                value = int(im.getexif().get(274, 1))
    except Exception:
        return 0, "none"
    return _ORIENTATIONS.get(value, (0, "none"))


def page_count(data: bytes) -> int:
    """How many images the file holds (the pages of a TIFF); only the first is read."""
    try:
        if data[:4] in (b"II*\x00", b"MM\x00*", b"II+\x00", b"MM\x00+"):
            import tifffile
            with tifffile.TiffFile(io.BytesIO(data)) as tf:
                return len(tf.pages)
        with _pil().open(io.BytesIO(data)) as im:
            return int(getattr(im, "n_frames", 1))
    except Exception:
        return 0


class SourceImage:
    """The original file, exactly as imported. Never modified; everything else is derived from it."""

    def __init__(self, data: bytes):
        self.data = bytes(data)
        if _is_heic(self.data):
            raise ImageError(HEIC_MESSAGE)
        w, h = pixel_size(self.data) or (0, 0)   # by its header, before anything is decoded
        if w * h > MAX_PIXELS:
            raise ImageError(f"This image is {w}×{h} pixels ({sround(w * h / 1e6):.0f} megapixels). GelScribe opens images up to "
                             f"{MAX_PIXELS // 1_000_000} megapixels. Make it smaller in your scanner's software and open that.")
        try:
            if self.data[:4] in (b"II*\x00", b"MM\x00*", b"II+\x00", b"MM\x00+"):
                arr, inverted, rng, icc = _decode_tiff(self.data)
            elif _is_png16_color(self.data):
                arr, inverted, rng, icc = _decode_png16(self.data)
            else:
                arr, inverted, rng, icc = _decode_pil(self.data)
        except ImageError:
            raise
        except Exception as e:   # anything the decoders can't read
            raise ImageError(UNREADABLE) from e
        #: the file stores whole-number counts as floating-point numbers (LI-COR's raw TIFFs); read as the same 16-bit integers
        self.counts_from_float = False
        counts = _whole_numbers(arr)
        if counts is not None:
            arr, self.counts_from_float = counts, True
        if arr.dtype.kind == "f":   # other floating-point values can't be kept exactly the way integers are
            raise ImageError(f"This image has {arr.dtype.itemsize * 8}-bit floating-point values, which GelScribe doesn't "
                             "support. Export it from your scanner's software as a 16-bit TIFF and open that.")
        if arr.dtype.kind in "iu" and arr.dtype.itemsize >= 4:   # 32-bit integers can't be kept exactly either (or shown as 16-bit)
            raise ImageError(f"This image has {arr.dtype.itemsize * 8}-bit integer values, which GelScribe doesn't support. "
                             "Export it from your scanner's software as a 16-bit TIFF and open that.")
        arr = _normalise(arr)
        #: the embedded colour profile's bytes, if the file has one: Strict stacking needs every gel to have the same
        self.icc_profile: Optional[bytes] = icc
        self.is_float = arr.dtype == np.float32
        self.bits = 32 if self.is_float else (16 if arr.dtype == np.uint16 else 8)
        max_value = 1.0 if self.is_float else float(2 ** self.bits - 1)
        if inverted:   # white-is-zero: the right way round, as the Mac app reads it
            arr = (max_value - arr).astype(arr.dtype) if not self.is_float else (1 - arr).astype(np.float32)
        self.pixels = arr
        self.scale = ValueScale(max_value, inverted)
        self.imagej_range = rng
        self.channels = 1 if arr.ndim == 2 else 3
        self.sha256 = hashlib.sha256(self.data).hexdigest()
        self._color: Optional[np.ndarray] = None
        self.gray = self._to_gray()

    def _unit(self) -> np.ndarray:
        """The pixels as float 0…1 (0 = black), in every channel the file has."""
        a = self.pixels.astype(np.float32)
        if self.is_float:
            lo, hi = float(np.nanmin(a)), float(np.nanmax(a))
            a = (a - lo) / (hi - lo) if hi > lo and (lo < 0 or hi > 1) else a
        else:
            a /= self.scale.max_value
        return a

    def _to_gray(self) -> np.ndarray:
        """Float 0…1 (0 = black), what analysis and the display mapping work on."""
        a = self._unit()
        if a.ndim == 3:
            return gray_of(a, self.icc_profile)
        return np.clip(np.nan_to_num(a), 0, 1).astype(np.float32)

    @property
    def color(self) -> Optional[np.ndarray]:
        """An RGB image's channels as float 0…1, (h, w, 3), what the figure's colour pixels are made from; None for gray."""
        if self.channels != 3:
            return None
        if self._color is None:
            self._color = np.clip(np.nan_to_num(self._unit()), 0, 1).astype(np.float32)
        return self._color

    def turned(self, q: int) -> "SourceImage":
        """The same file q quarter turns clockwise: pixels reordered, nothing resampled, so Strict allows it."""
        q %= 4
        if q == 0:
            return self
        memo = self.__dict__.setdefault("_turns", {})   # made once: a change of angle turns the same picture again
        if q not in memo:
            t = copy.copy(self)
            t.pixels = np.ascontiguousarray(np.rot90(self.pixels, -q, axes=(0, 1)))
            t.gray = np.ascontiguousarray(np.rot90(self.gray, -q))
            t._color = None   # made again from the turned pixels when wanted
            t._turns = {}
            t._flips = {}
            t.__dict__.pop("_wedges", None)
            memo[q] = t
        return memo[q]

    def flipped(self, flip: str) -> "SourceImage":
        """The same file mirrored left-right and/or top-bottom ("horizontal", "vertical", "both"): pixels moved, never
        changed, so Strict allows it."""
        lr, tb = flip_mirrors(flip)
        if not (lr or tb):
            return self
        memo = self.__dict__.setdefault("_flips", {})
        if flip not in memo:
            axes = tuple(a for a, on in ((1, lr), (0, tb)) if on)
            t = copy.copy(self)
            t.pixels = np.ascontiguousarray(np.flip(self.pixels, axis=axes))
            t.gray = np.ascontiguousarray(np.flip(self.gray, axis=axes))
            t._color = None
            t._turns = {}
            t._flips = {}
            t.__dict__.pop("_wedges", None)
            memo[flip] = t
        return memo[flip]

    @property
    def width(self) -> int:
        return self.pixels.shape[1]

    @property
    def height(self) -> int:
        return self.pixels.shape[0]

    @property
    def color_model(self) -> str:
        return "Gray" if self.channels == 1 else "RGB"


# ---------------------------------------------------------------------------------------------------- gray ops


def median_4096(img: np.ndarray, include: Optional[np.ndarray] = None) -> float:
    """Histogram median, exact to 1/4096 (as the Mac app)."""
    v = img if include is None else img[include]
    if v.size == 0:
        return 1.0
    hist = np.bincount((v * 4095).astype(np.int64).ravel(), minlength=4096)
    acc = np.cumsum(hist)
    b = int(np.argmax(acc * 2 >= v.size))
    return b / 4095


def quantized(img: np.ndarray) -> np.ndarray:
    """Float 0…1 as the 16-bit level every display mapping looks up (the value times 65535, truncated)."""
    return np.clip(img * 65535, 0, 65535).astype(np.uint16)


def percentile_65536(img: np.ndarray, q: float) -> float:
    """img: float 0…1, or its 16-bit levels (quantized)."""
    levels = img if img.dtype == np.uint16 else (img * 65535).astype(np.int64)
    hist = np.bincount(levels.ravel(), minlength=65536)
    target = int(img.size * q / 100)
    acc = np.cumsum(hist)
    idx = np.nonzero(acc > target)[0]
    return float(idx[0]) / 65535 if idx.size else 1.0


_POOL: Optional[ThreadPoolExecutor] = None


def _bands(h: int, work, serial_below: int = 1 << 18, pixels: int = 0):
    """work(r0, r1) over bands of rows, on every core (numpy lets go of the GIL), in order; the results as a list."""
    global _POOL
    n = os.cpu_count() or 1
    if n < 2 or pixels < serial_below or h < 4:
        return [work(0, h)]
    if _POOL is None:
        _POOL = ThreadPoolExecutor(max_workers=n, thread_name_prefix="gelscribe-rotate")
    edges = np.linspace(0, h, min(n * 2, h) + 1).astype(int)
    return [f.result() for f in [_POOL.submit(work, int(a), int(b)) for a, b in zip(edges, edges[1:])]]


def _turn(h: int, w: int, degrees: float):
    """The turn of rotated(): its cosine and sine, the centre, and the columns' and rows' offsets from it (float32 all)."""
    t = degrees * math.pi / 180   # in double precision until here, as on the Mac
    c, s = np.float32(math.cos(t)), np.float32(math.sin(t))
    cx, cy = np.float32((w - 1) / 2), np.float32((h - 1) / 2)
    dx = np.arange(w, dtype=np.float32) - cx
    dy = np.arange(h, dtype=np.float32) - cy
    return c, s, cx, cy, dx, dy


def _source_coords(turn, r0: int, r1: int):
    """Where rows r0 up to r1 of the turned picture come from in the original (x and y, float32): the same arithmetic as for
    a whole picture, row by row."""
    c, s, cx, cy, dx, dy = turn
    sx = (c * dx)[None, :] - (s * dy[r0:r1])[:, None] + cx
    sy = (s * dx)[None, :] + (c * dy[r0:r1])[:, None] + cy
    return sx, sy


def rotation_inside(h: int, w: int, degrees: float) -> np.ndarray:
    """Where rotated() takes its pixels from the picture (True) rather than filling: the rest is the corners it uncovers."""
    turn = _turn(h, w, degrees)

    def band(r0, r1):
        sx, sy = _source_coords(turn, r0, r1)
        x0, y0 = np.floor(sx).astype(np.int64), np.floor(sy).astype(np.int64)
        return (x0 >= 0) & (y0 >= 0) & (x0 < w - 1) & (y0 < h - 1)
    return np.concatenate(_bands(h, band, pixels=h * w))


def rotated(img: np.ndarray, degrees: float, fill: float, levels: bool = False) -> np.ndarray:
    """Rotates about the centre (bilinear), keeping the canvas size; uncovered corners get fill. Positive degrees
    turn the picture counter-clockwise on screen. A colour image (h, w, 3) is turned in one pass, every channel as a gray
    one would be (fill: one gray for all, or one for each); the rows are split over the cores. levels: the result as the 16-bit
    levels (quantized) instead, made band by band as it goes."""
    if abs(degrees) <= 1e-6:
        return quantized(img) if levels else img
    h, w = img.shape[:2]
    turn = _turn(h, w, degrees)
    out = np.empty(img.shape, dtype=np.uint16 if levels else np.float32)
    flat = img.reshape(h * w, *img.shape[2:])
    filled = np.asarray(fill, dtype=np.float32)

    def band(r0, r1):
        sx, sy = _source_coords(turn, r0, r1)
        x0, y0 = np.floor(sx).astype(np.int64), np.floor(sy).astype(np.int64)
        ok = (x0 >= 0) & (y0 >= 0) & (x0 < w - 1) & (y0 < h - 1)
        x0o, y0o = x0[ok], y0[ok]
        fx, fy = sx[ok] - x0o.astype(np.float32), sy[ok] - y0o.astype(np.float32)
        at = y0o * w + x0o
        if img.ndim == 3:
            fx, fy = fx[:, None], fy[:, None]
        top = flat[at] * (1 - fx) + flat[at + 1] * fx
        bot = flat[at + w] * (1 - fx) + flat[at + w + 1] * fx
        piece = np.empty((r1 - r0,) + img.shape[1:], dtype=np.float32)
        piece[...] = filled
        piece[ok] = top * (1 - fy) + bot * fy
        out[r0:r1] = quantized(piece) if levels else piece
    _bands(h, band, pixels=h * w)
    return out


_CROSS = ndimage.generate_binary_structure(2, 1)


def _is_wedge(region: np.ndarray, px: np.ndarray, v: np.float32, mode: np.float32, tol: np.float32) -> bool:
    """Whether the flat region (a mask; value v, holding at least one image corner) is what a rotation leaves: at every corner it holds,
    the part of the image on one side of a straight line that is neither horizontal nor vertical. Two such corners may touch along the
    image's edge. The line is measured from the image's edge inwards, column by column (row by row for a steep one)."""
    h, w = px.shape
    # near the edge a JPEG's or a resampled picture's fill wavers, so what counts as fill is a little wider than the flat region
    near = np.abs(px - v) <= max(tol, np.float32(abs(mode - v) * np.float32(0.25)))

    def corner(right: bool, bottom: bool, rows: bool) -> Optional[tuple[int, float]]:
        """The wedge at one corner, looking from it along one side and into the picture: how many pixels it covers, or None."""
        m = near[::-1 if bottom else 1, ::-1 if right else 1]
        m = m if rows else m.T   # (along the side, into the picture)
        U, D = m.shape
        d = np.where(m.all(axis=1), D, np.argmin(m, axis=1))
        ends = np.nonzero(d <= 1)[0]   # the wedge's tip, or a one-pixel seam along the edge to the next one
        depth = d[:ends[0]] if ends.size else d
        open_ = np.nonzero(depth < D)[0]   # where the line is inside the image
        if len(open_) < 8:
            return None
        # the line through most of the points: the median slope between points half the range apart, then the median offset
        half = len(open_) // 2
        i, j = open_[:len(open_) - half], open_[half:]
        b = float(np.median((depth[j] - depth[i]) / (j - i)))
        a = float(np.median(depth[open_] - b * open_))
        if abs(b) < 0.004 or abs(b) * len(open_) < 2:   # level: a border or a band across, not a rotation
            return None
        # gel as dark or as light as the fill may touch it and make it look deeper here and there; it is never shallower
        n = len(depth)
        line = np.minimum(a + b * np.arange(n), float(D))
        area = float(np.maximum(0, line).sum())
        off = np.minimum(depth - line, 1.5)
        short, long = int((depth < line - 1.5).sum()), int((depth > line + 3).sum())
        if n < U and a + b * n > 3.5 + abs(b):   # where it ends the line has reached the image's edge
            return None
        # the end of a thin saturated band is only a few rows deep, so its curve must be told from a straight line by less than a
        # pixel (whole pixels alone put a straight line about 0.3 off)
        if max(0.0, float(line.max())) < 8 and math.sqrt(float((off * off).sum()) / n) > 0.42:
            return None
        return (len(open_), area) if short <= 1 + n // 200 and long * 4 <= n else None

    covered, corners = 0.0, 0
    for right, bottom in ((False, False), (True, False), (False, True), (True, True)):
        if not region[h - 1 if bottom else 0, w - 1 if right else 0]:
            continue
        corners += 1
        fits = [f for f in (corner(right, bottom, False), corner(right, bottom, True)) if f is not None]
        if fits:
            covered += max(fits, key=lambda f: f[0])[1]
    # and the wedges are all there is of it, but for a one-pixel seam between two: nothing else flat hangs on to them
    return covered > 0 and float(region.sum()) <= covered * 1.1 + (w + h if corners > 1 else 50)


def flat_corners(img: np.ndarray, tol: float = 1 / 255, min_pixels: int = 500) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """The flat regions that hold a corner and differ from the background, each dilated by 3 px: (wedges, lighter, darker). wedges is
    what padding_mask gives; the others are image data, mostly the empty scanner around a membrane, by the side of the background
    they are on."""
    h, w = img.shape
    masks = [np.zeros(img.shape, dtype=bool) for _ in range(3)]
    if w <= 2 or h <= 2:
        return tuple(masks)
    tol = np.float32(tol)
    hist = np.bincount(np.floor(img * np.float32(255) + np.float32(0.5)).astype(np.int64).ravel(), minlength=256)
    mode = np.float32(int(np.argmax(hist))) / np.float32(255)
    seen = np.zeros(img.shape, dtype=bool)
    for (y, x) in [(0, 0), (0, w - 1), (h - 1, 0), (h - 1, w - 1)]:
        if seen[y, x]:
            continue
        v = np.float32(img[y, x])
        if abs(v - mode) <= np.float32(8 / 255):
            continue   # the background itself, even if flat
        lab, _ = ndimage.label((np.abs(img - v) <= tol) & ~seen, structure=_CROSS)
        region = lab == lab[y, x]
        seen |= region
        if int(region.sum()) >= min_pixels:
            masks[0 if _is_wedge(region, img, v, mode, tol) else 1 if v > mode else 2] |= region
    return tuple(ndimage.binary_dilation(m, structure=_CROSS, iterations=3) if m.any() else m for m in masks)


def padding_mask(img: np.ndarray, tol: float = 1 / 255, min_pixels: int = 500) -> np.ndarray:
    """The flat wedges left in the corners when an image was rotated before export, dilated by 3 px.

    A wedge is a perfectly flat region that contains an image corner and whose value differs from the image's most
    common value (contrast-stretched exports often clip the gel background itself to one flat value reaching the
    corners, and that is gel, not padding). And it is cut off by one slanted straight line (_is_wedge): a saturated band that reaches
    a corner, or a corner of uneven background clipped to white, is image data."""
    return flat_corners(img, tol, min_pixels)[0]


def lookup_table(d: DisplaySettings, black: Optional[float] = None, white: Optional[float] = None,
                 invert: bool = False) -> np.ndarray:
    """65536-entry map from source value to 8-bit output: every 16-bit level keeps its own entry. black and white: the range
    to map, instead of d's own (a colour channel's), with d's gamma and invert. invert: turned over once more on top of d's."""
    lo = d.black if black is None else black
    hi = max(d.white if white is None else white, lo + 1e-9)
    v = (np.arange(65536, dtype=np.float64) / 65535 - lo) / (hi - lo)
    v = np.clip(v, 0, 1)
    if d.gamma != 1:
        v = v ** (1 / d.gamma)
    if d.invert != invert:
        v = 1 - v
    return np.floor(v * 255 + 0.5).astype(np.uint8)


def channel_tables(d: DisplaySettings) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """The tables a colour gel's red, green and blue go through: a channel with its own range in d.channels gets a table of its
    own (with the shared gamma and invert), the others the shared table."""
    shared = lookup_table(d)

    def table(l) -> np.ndarray:
        return shared if l is None else lookup_table(d, l.black, l.white, l.invert)
    return table(d.channels.red), table(d.channels.green), table(d.channels.blue)


def render_gray(img: np.ndarray, d: DisplaySettings, crop: Optional[PixelRect] = None) -> np.ndarray:
    """8-bit rendering of crop with the display mapping applied: gray, or RGB for a (h, w, 3) image, each channel mapped
    the way a gray one is. img: float 0…1, or its 16-bit levels (quantized), which skip the float work."""
    if crop is not None:
        h, w = img.shape[:2]
        r = crop.normalized(w, h)
        x0, y0 = int(np.floor(r.x0 + 0.5)), int(np.floor(r.y0 + 0.5))
        x1, y1 = min(w, int(np.floor(r.x1 + 0.5))), min(h, int(np.floor(r.y1 + 0.5)))
        img = img[y0:max(y0 + 1, y1), x0:max(x0 + 1, x1)]
    lv = img if img.dtype == np.uint16 else quantized(img)
    if lv.ndim == 3 and lv.shape[2] == 3 and not d.channels.is_empty:   # a colour gel with a range of its own for a channel
        out = np.empty(lv.shape, dtype=np.uint8)
        for c, t in enumerate(channel_tables(d)):
            out[..., c] = np.take(t, lv[..., c])
        return out
    table = lookup_table(d)
    if lv.size < (1 << 21):
        return np.take(table, lv)
    out = np.empty(lv.shape, dtype=table.dtype)   # a big picture: the rows split over the cores
    _bands(lv.shape[0], lambda r0, r1: np.take(table, lv[r0:r1], out=out[r0:r1]), pixels=lv.size)
    return out


def auto_display(img: np.ndarray, keeping: DisplaySettings) -> DisplaySettings:
    """Levels spanning the 0.1–99.9th percentile, for 16-bit scans that arrive nearly black."""
    d = DisplaySettings(keeping.black, keeping.white, keeping.gamma, keeping.invert, keeping.bands_dark)
    d.black, d.white = percentile_65536(img, 0.1), percentile_65536(img, 99.9)
    if d.white - d.black < 1e-5:
        d.black, d.white = 0.0, 1.0
    return d


# ---------------------------------------------------------------------------------------------------- working image


@dataclass
class GelStats:
    """The gel's values inside the crop, padding left out: what brightness & contrast work from."""
    range: tuple[float, float]
    auto: tuple[float, float]
    counts: np.ndarray


class WorkingImage:
    """What detection works on, plus the pixels the figure shows.

    Analysis always fills padding (so wedge edges don't read as bands) and zeroes it in the darkness map. Whether any
    of that reaches the figure is up to the project: in Strict mode the figure gets the original pixels, cropped."""

    def __init__(self, source: SourceImage, project: GelProject):
        source = source.turned(project.turn).flipped(project.flip)   # lossless, so before everything, Strict or not
        self.source = source
        self.strict = project.strict
        self.rotation = project.effective_rotation
        self.fill_padding_in_figure = project.effective_fill_padding
        img = source.gray.copy()
        corners = source.__dict__.get("_wedges")   # the flat corners and the background of the original: the same for every angle
        if corners is None:
            pad, lighter, darker = flat_corners(img)
            surround = pad | lighter | darker if lighter.any() or darker.any() else None
            corners = source._wedges = (pad, lighter, darker, surround, median_4096(img, ~(pad if surround is None else surround)))
        pad, lighter, darker, surround, bg = corners
        img[pad] = bg
        clean = img
        if surround is not None:
            clean = img.copy()
            clean[surround] = bg
            lighter, darker = pad | lighter, pad | darker
        self._pad0 = pad   # the old wedges of the original, for the figure's pixels (see _processed)
        if abs(self.rotation) > 1e-6:
            img = rotated(img, self.rotation, bg)
            outside = ~rotation_inside(img.shape[0], img.shape[1], self.rotation)   # the corners it uncovered

            def moved(mask: np.ndarray) -> np.ndarray:
                return outside | (rotated(mask.astype(np.float32), self.rotation, 1.0) > 0.5) if mask.any() else outside
            pad = moved(pad)
            if surround is not None:
                clean = rotated(clean, self.rotation, bg)
                surround, lighter, darker = moved(surround), moved(lighter), moved(darker)
            else:
                clean = img
            bg = median_4096(clean, ~(pad if surround is None else surround))
        #: the picture with the padding and the empty surround filled: what detection and the Auto range go by
        self.analysis = clean
        #: the same with only the padding filled: the scan as it is, for measuring and for bands that reach a corner
        self.picture = img
        self.padding = pad
        # what detection and the Auto range leave out: the padding and the surround. Flat and lighter than the background is empty
        # scanner when bands are dark; when they are light it may be a saturated band, so it stays visible to detection
        self._surround = pad if surround is None else surround
        self._lighter, self._darker = (pad, pad) if surround is None else (lighter, darker)
        self.background = float(bg)
        self._levels: dict = {}   # the 16-bit levels of the pixels each display mapping looks up, made once (see levels)
        self.figure_fill = {"background": self.background, "white": 1.0}.get(
            project.fill_mode, float(min(1, max(0, project.fill_value))))

    @property
    def width(self) -> int:
        return self.analysis.shape[1]

    @property
    def height(self) -> int:
        return self.analysis.shape[0]

    def gel_stats(self, crop: PixelRect, bins: int = 256) -> GelStats:
        r = crop.normalized(self.width, self.height)
        x0, y0 = int(np.floor(r.x0 + 0.5)), int(np.floor(r.y0 + 0.5))
        x1, y1 = min(self.width, int(np.floor(r.x1 + 0.5))), min(self.height, int(np.floor(r.y1 + 0.5)))
        sub = self.analysis[y0:y1, x0:x1]
        keep = ~self._surround[y0:y1, x0:x1]
        vals = sub[keep]
        if vals.size == 0:
            return GelStats((0.0, 1.0), (0.0, 1.0), np.zeros(bins, dtype=np.int64))
        fine = np.bincount((vals * 65535).astype(np.int64), minlength=65536)
        return self._stats(fine, vals.size, bins)

    def channel_stats(self, channel: int, crop: PixelRect, bins: int = 256) -> Optional[GelStats]:
        """gel_stats for one channel of a colour gel (0 red, 1 green, 2 blue): that channel's 16-bit levels in the figure's pixels
        (fill and rotation done) inside crop, padding left out. None for a gray gel."""
        if not 0 <= channel < 3 or self.source.channels != 3:
            return None
        lv = self.levels(color=True)
        if lv.shape[:2] != (self.height, self.width):
            return None
        r = crop.normalized(self.width, self.height)
        x0, y0 = int(np.floor(r.x0 + 0.5)), int(np.floor(r.y0 + 0.5))
        x1, y1 = min(self.width, int(np.floor(r.x1 + 0.5))), min(self.height, int(np.floor(r.y1 + 0.5)))
        vals = lv[y0:y1, x0:x1, channel][~self._surround[y0:y1, x0:x1]]
        if vals.size == 0:
            return GelStats((0.0, 1.0), (0.0, 1.0), np.zeros(bins, dtype=np.int64))
        return self._stats(np.bincount(vals.astype(np.int64), minlength=65536), vals.size, bins)

    def _stats(self, fine: np.ndarray, n: int, bins: int) -> GelStats:
        """Range, Auto range and a bins-step histogram from a count of every 16-bit level (n pixels in all, at least one)."""
        nz = np.nonzero(fine)[0]
        lo, hi = int(nz[0]), int(nz[-1])
        acc = np.cumsum(fine)

        def pct(q):
            idx = np.nonzero(acc > int(n * q / 100))[0]
            return int(idx[0]) if idx.size else hi

        levels = float((1 << min(max(self.source.bits if not self.source.is_float else 16, 1), 16)) - 1)
        bins = max(1, min(bins, int(np.floor((hi - lo) / 65535 * levels + 0.5)) + 1))
        span = float(max(hi - lo, 1))
        idx = np.arange(lo, hi + 1)
        f = fine[lo:hi + 1]
        b = np.minimum(bins - 1, ((idx - lo) / span * bins).astype(np.int64))
        counts = np.bincount(b, weights=f, minlength=bins).astype(np.int64)
        a, z = pct(0.1), max(pct(99.9), pct(0.1) + 1)
        return GelStats((lo / 65535, max(hi, lo + 1) / 65535), (a / 65535, z / 65535), counts)

    def darkness(self, bands_dark: bool) -> np.ndarray:
        """Signal strength on a 0…255 scale (bands positive), padding zeroed. A faint scan (a 16-bit gel using a
        sliver of its range) is scaled up so snapping sees its bands; gels spanning half the scale or more aren't."""
        st = self.gel_stats(PixelRect(0, 0, self.width, self.height), bins=1)
        gain = max(1.0, 0.5 / max(st.auto[1] - st.auto[0], 1e-6))
        d = (self.background - self.picture) if bands_dark else (self.picture - self.background)
        out = np.maximum(0, d) * 255 * gain
        out[self._lighter if bands_dark else self._darker] = 0
        return out.astype(np.float32)

    def _processed(self, color: bool = False, levels: bool = False) -> np.ndarray:
        """Non-strict figure pixels: the original gray, old wedges optionally painted, rotated. color: an RGB image's
        channels instead (same wedges, same rotation, same fill), else the gray copy every analysis uses."""
        img = self.source.color.copy() if color and self.source.color is not None else self.source.gray.copy()
        if self.fill_padding_in_figure:
            img[self._pad0] = self.figure_fill
        if abs(self.rotation) > 1e-6:
            return rotated(img, self.rotation, self.figure_fill, levels)
        return quantized(img) if levels else img

    def levels(self, color: bool = False, original: bool = False) -> np.ndarray:
        """The figure's pixels (processed: fill and rotation done; or original: the source as it is) as 16-bit levels, gray or
        for color an (h, w, 3) array. Made on first use and kept, so a change of display range is one table lookup."""
        key = (color, original)
        if key not in self._levels:
            if original:
                f = self.source.color if color else self.source.gray
            else:
                f = self._processed(color=color, levels=True)
            self._levels[key] = f if f.dtype == np.uint16 else quantized(f)
        return self._levels[key]

    def figure_image(self, project: GelProject) -> np.ndarray:
        """The gel as it goes into the figure. Strict: the original pixels cropped on whole pixels (same values,
        type and channels). Otherwise: fill, rotation and the display mapping applied, as 8-bit gray, or 8-bit RGB for a
        colour image."""
        r = project.effective_crop(self.width, self.height)
        if project.strict:
            return self.source.pixels[int(r.y0):int(r.y1), int(r.x0):int(r.x1)]
        return render_gray(self.levels(color=self.source.channels == 3), project.effective_display, r)

    def view_image(self, project: GelProject, enhance: bool = False) -> np.ndarray:
        """Full frame for the editing canvas, as 8-bit gray or RGB. Brightness & contrast always show here; in a
        Strict project they stay on screen (like ImageJ's display range before Apply)."""
        rgb = self.source.channels == 3   # a colour image stays in colour, whatever the display range does to it
        if enhance:   # the levels come from the gray copy, as for analysis
            shown = self.levels(color=rgb, original=project.strict)
            base = self.levels(original=project.strict) if rgb else shown
            return render_gray(shown, auto_display(base, DisplaySettings(invert=project.display.invert)))
        if project.strict and project.display.is_identity:
            px = self.source.pixels
            if self.source.is_float:
                return render_gray(self.source.gray, DisplaySettings())
            return (px >> 8).astype(np.uint8) if px.dtype == np.uint16 else px
        return render_gray(self.levels(color=rgb, original=project.strict), project.display)


def start_inverted(d: DisplaySettings, source: SourceImage) -> None:
    """A LI-COR raw scan, which opens as bright bands on a dark background, shown inverted instead: dark bands on light. Any other image
    is left as it is. bands_dark stays: it says which way round the bands are in the scanner's values, which finding, snapping and
    measuring read; invert changes only how the gel is drawn."""
    if source.counts_from_float:
        d.invert = True


def initial_display(w: WorkingImage) -> DisplaySettings:
    """Where brightness & contrast start for a new image, the way ImageJ opens it: the range ImageJ saved in the
    file, else for 16-bit images their darkest to brightest value, else unchanged. A scan of counts that were stored
    as floating-point numbers starts at its Auto range instead, with the band polarity taken from the picture."""
    d = DisplaySettings()
    if w.source.imagej_range is not None:
        d.set_range(w.source.imagej_range[0], w.source.imagej_range[1], w.source.scale)
    elif w.source.counts_from_float:
        # raw scanner counts: one saturated speck would stretch darkest-to-brightest until the gel is black, so start at
        # the Auto range, and take the bands as bright when most of the picture (the background) sits at its dark end
        lo, hi = w.gel_stats(PixelRect(0, 0, w.width, w.height)).auto
        d.black, d.white = lo, hi
        middle = percentile_65536(w.analysis, 50)
        d.bands_dark = middle - lo > hi - middle
    elif w.source.bits > 8:
        lo, hi = w.gel_stats(PixelRect(0, 0, w.width, w.height)).range
        if hi > lo:
            d.black, d.white = lo, hi
    if w.source.bits > 8 and not w.source.counts_from_float:
        # Any other 16-bit scan: light bands when the background, which is most of the picture, is clearly near its dark end. In
        # between it stays dark on light, as most stained gels and films are.
        stats = w.gel_stats(PixelRect(0, 0, w.width, w.height))
        lo, hi = stats.auto
        if len(stats.counts) > 1:   # (a picture of one gray says nothing)
            d.bands_dark = percentile_65536(w.analysis, 50) - lo >= 0.42 * (hi - lo)
    return d
