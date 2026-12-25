"""How far a gel is turned, judged from its bands (as the Mac app works it out).

A band runs straight across its lane, so on a gel that was turned under the scanner every band leans by the same angle. The lean of
each band is measured by itself; what most of them say is the gel's tilt. Bands that stand on one line in different lanes (a loading
control, two ladders) then make it finer, since a small angle shows best over a long distance."""
from __future__ import annotations

import math
from typing import NamedTuple, Optional

import numpy as np

from . import detect
from .image import rotated
from .model import PixelRect, sround


class TiltGuess(NamedTuple):
    #: the turn that would level the bands: degrees to add to the gel's angle, positive counter-clockwise
    degrees: float
    #: about how far off that may be, in degrees, going by how much the bands differ from one another
    spread: float

    @property
    def is_rough(self) -> bool:
        """The bands (or pieces of one) don't agree well: the angle is worth a look, not to be trusted."""
        return self.spread > 0.5


class _Lean(NamedTuple):
    x: float
    y: float
    slope: float
    width: float
    weight: float


def tilt(dark: np.ndarray) -> Optional[TiltGuess]:
    """The tilt of the gel whose signal map is dark. None when there are too few bands to tell, or they don't agree."""
    small = detect._shrunk(np.asarray(dark, dtype=np.float32), max(1, int(sround(max(dark.shape) / 1200))))
    if small.shape[1] < 20 or small.shape[0] < 10:
        return None
    # A leaning band that is also a little bent is found in pieces, more easily where it happens to be level, which makes any tilt
    # look smaller. So the map is levelled by what was found and looked at again. (Slopes are rows per column.)
    degrees, bands, turn, spread = _start(small), [], 0.0, 0.0
    for _ in range(4):
        bands = _leans(small if degrees == 0 else rotated(small, degrees, 0.0))
        if len(bands) < 3:
            return None
        turn = _weighted_median([(b.slope, b.weight) for b in bands])
        off = _weighted_median([(abs(b.slope - turn), b.weight) for b in bands])
        # how many bands that amounts to, were they all of one weight: one strong band or scratch must not speak for the gel
        count = sum(b.weight for b in bands) ** 2 / sum(b.weight ** 2 for b in bands)
        if not count >= 4:
            return None
        spread = 1.853 * off / math.sqrt(count) + 0.0017   # the scatter of a median of that many
        degrees += math.degrees(math.atan(turn))
        if abs(turn) < 0.0009:
            break
    row = _common_row(bands, turn, spread)
    if row is not None:
        degrees += math.degrees(math.atan(row) - math.atan(turn))
    off = math.degrees(math.atan(spread))
    return TiltGuess(degrees, off) if abs(degrees) <= 28 and off <= 0.8 else None


def tilt_inside(dark: np.ndarray, crop: PixelRect) -> Optional[TiltGuess]:
    """tilt of what the figure shows of a gel: writing, a label or a neighbouring gel outside its crop has no say."""
    if not all(math.isfinite(v) for v in (crop.x0, crop.x1, crop.y0, crop.y1)):
        return None
    h, w = dark.shape
    x0, x1, y0, y1 = max(0, int(crop.x0)), min(w, int(crop.x1)), max(0, int(crop.y0)), min(h, int(crop.y1))
    return tilt(dark[y0:y1, x0:x1]) if x0 < x1 and y0 < y1 else None


def _start(m: np.ndarray) -> float:
    """Roughly the turn that levels the bands, to look closer from: a band is only found while it is nearly level, so a small copy of
    the map is tried at one angle after another (every 4 degrees up to 24), and the one that shows the most band wins."""
    little = detect._shrunk(m, max(1, m.shape[1] // 500))
    angles = [(k - 6) * 4.0 for k in range(13)]
    score = [sum(min(b.width, 60) * min(b.height, 6) * min(b.rows, 8) for b in detect._marks(rotated(little, a, 0.0) if a else little))
             for a in angles]
    best = max(range(13), key=score.__getitem__)
    return angles[best] if score[best] > 1.05 * score[6] else 0.0   # as it is unless another angle is clearly better


def _leans(m: np.ndarray) -> list:
    """The slope of each mark of a map, within its own width, and how much it counts: a wide, strong band that one slope explains
    well counts most."""
    found = [b for b in detect._marks(m) if b.width >= 8]
    if len(found) < 3:
        return []
    s = detect._smooth2d(m, 1.5).astype(np.float64)
    H, W = s.shape

    def lean(b, t: float) -> Optional[tuple]:
        """The slope in a window that leans by t, and how much of the picture there it leaves unexplained."""
        r, up, cx = max(3, int(0.4 * b.width)), max(4, int(b.rows)) + 1, int(b.x)
        if cx - r < 0 or cx + r >= W:
            return None
        ends = (b.y + t * (cx - r - b.x), b.y + t * (cx + r - b.x))
        if min(ends) - up < 0 or max(ends) + up >= H - 1:
            return None
        xs = np.arange(cx - r, cx + r + 1)
        at = b.y + np.arange(-up, up + 1)[:, None] + t * (xs - b.x)[None, :]
        i = at.astype(np.int64)
        f = at - i
        p = s[i, xs] * (1 - f) + s[i + 1, xs] * f
        a, d = (p[1:-1, 2:] - p[1:-1, :-2]) / 2, (p[2:, 1:-1] - p[:-2, 1:-1]) / 2
        ab, bb, aa = float((a * d).sum()), float((d * d).sum()), float((a * a).sum())
        if not bb > 0:
            return None
        u = -ab / bb
        return u, max(0.0, aa + 2 * u * ab + u * u * bb) / bb

    # next to real bands, marks this weak are mostly grain and dust, which lean any way
    weak = 0.3 * sorted(b.height for b in found)[len(found) * 9 // 10]
    out, t = [], 0.0
    for _ in range(3):
        out = []
        for b in found:
            l = lean(b, t)
            if l is not None and abs(l[0] + t) < 0.5:
                strength = 0.01 if b.height < weak else min(max(b.height - 1, 0.02), 5)
                out.append(_Lean(b.x, b.y, l[0] + t, b.width, min(b.width, 60) * strength / (1 + 20 * l[1])))
        if len(out) < 3:
            return []
        t = _weighted_median([(b.slope, b.weight) for b in out])
    return out


def _common_row(bands: list, near: float, spread: float) -> Optional[float]:
    """The slope near near along which the most bands of different lanes stand on common lines."""
    usual, half = float(np.median([b.width for b in bands])), max(3 * spread, 0.009)
    # the strongest will do: a picture full of specks has thousands of pairs that say nothing
    b = sorted(bands, key=lambda b: -b.weight)[:250]
    x, y, w = (np.array([getattr(q, k) for q in b]) for k in ("x", "y", "weight"))
    i, j = np.triu_indices(len(b), 1)
    dx, dy = x[j] - x[i], y[j] - y[i]
    dy, dx = np.where(dx < 0, -dy, dy), np.abs(dx)
    ok = (dx > 0.8 * usual) & (np.abs(dy) < dx * (abs(near) + half) + 15)
    if np.count_nonzero(ok) < 3:
        return None
    dx, dy, weight = dx[ok], dy[ok], np.sqrt(w[i] * w[j])[ok]
    slopes = near - half + 0.0008 * np.arange(int(math.floor(2 * half / 0.0008 + 1e-9)) + 1)
    fit = np.empty(len(slopes))
    for k, t in enumerate(slopes):
        z = (dy - dx * t) / (2.5 + 0.004 * dx)
        fit[k] = float((weight * np.where(np.abs(z) > 5, 0.0, np.exp(-0.5 * z * z))).sum())
    most = float(fit.max())
    if not most > 0:
        return None
    # far from what the bands themselves say it takes more to be believed: neighbouring lanes can line up by chance
    return float(slopes[int(np.argmax(fit / most - 0.06 * ((slopes - near) / spread) ** 2))])


def _weighted_median(v: list) -> float:
    v = sorted(v, key=lambda p: p[0])
    half, total = sum(w for _, w in v) / 2, 0.0
    for value, w in v:
        total += w
        if total >= half:
            return value
    return v[-1][0] if v else 0.0
