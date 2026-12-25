"""Band snapping, lane and band detection, with SciPy (the Mac app reproduces these same SciPy functions).

What finds lanes and ladder bands works in single precision and adds in the same order as the Mac app, so both give the same numbers."""
from __future__ import annotations

import math
from bisect import bisect_left
from dataclasses import dataclass, field
from typing import NamedTuple, Optional

import numpy as np
from scipy.ndimage import gaussian_filter1d, maximum_filter1d, minimum_filter1d
from scipy.signal import find_peaks, peak_prominences, peak_widths

from .model import sround


def _half_max_center(prof: np.ndarray, peaks: np.ndarray, props: dict) -> list[tuple[float, float, float]]:
    """(left, right, centre) of each peak at half its prominence, as scipy.signal.peak_widths gives them."""
    if len(peaks) == 0:
        return []
    _, _, left, right = peak_widths(prof, peaks, rel_height=0.5,
                                    prominence_data=(props["prominences"], props["left_bases"], props["right_bases"]))
    if prof.dtype == np.float32:
        # the crossings again in single precision, so a centre that falls on a half row rounds as on the Mac
        h = prof[peaks] - props["prominences"].astype(np.float32) * np.float32(0.5)
        i, j = np.floor(left).astype(int), np.ceil(right).astype(int)
        i1, j1 = np.minimum(i + 1, len(prof) - 1), np.maximum(j - 1, 0)
        with np.errstate(divide="ignore", invalid="ignore"):
            left = np.where(prof[i] < h, i + ((h - prof[i]) / (prof[i1] - prof[i])).astype(np.float64), left)
            right = np.where(prof[j] < h, j - ((h - prof[j]) / (prof[j1] - prof[j])).astype(np.float64), right)
    return [(float(l), float(r), (float(l) + float(r)) / 2) for l, r in zip(left, right)]


def snap_band(dark: np.ndarray, x: float, y: float, lane_width: float, window: float = 25,
              rows: Optional[tuple[float, float]] = None) -> Optional[float]:
    """The centre of the band under a click: the nearest peak (half-max midpoint) in the lane around x within
    ±window px of y. None when nothing band-like is there; the caller keeps the raw click. With rows, only a band whose
    centre is inside those rows counts, so snapping never carries a mark out of the rows its gel shows in the figure."""
    h, w = dark.shape
    half = max(3.0, lane_width * 0.25)
    x0, x1 = max(0, int(x - half)), min(w, int(x + half) + 1)
    pad = int(window) + 40
    y0, y1 = max(0, int(y) - pad), min(h, int(y) + pad + 1)
    if x0 >= x1 or y1 - y0 <= 5:
        return None
    prof = dark[y0:y1, x0:x1].mean(axis=1).astype(np.float64)
    prof = gaussian_filter1d(prof, sigma=2, mode="reflect", truncate=4.0)
    top = float(prof.max())
    if top <= 2:
        return None
    peaks, props = find_peaks(prof, prominence=max(1.5, 0.12 * top), distance=6)
    local = y - y0
    best = None
    for l, r, c in _half_max_center(prof, peaks, props):
        if rows is not None and not rows[0] <= sround(y0 + c) <= rows[1]:
            continue
        d = 0.0 if l <= local <= r else abs(c - local)
        if d <= window and (best is None or d < best[0]):
            best = (d, c)
    if best is None:
        return None
    return float(math.floor(y0 + best[1] + 0.5))


# ---------------------------------------------------------------------------------------------------- detection


@dataclass
class LaneFit:
    centers: list[float] = field(default_factory=list)
    width: float = 0.0
    pitch: float = 0.0


@dataclass
class DetectedBand:
    #: midpoint of the half-maximum interval, which stays right on saturated, flat-topped bands
    y: float
    fwhm: float
    prominence: float


class LaneLine(NamedTuple):
    """A lane as a line down its gel, in that gel's own pixels."""
    #: the centre column at row 0
    x: float
    #: how many columns it moves right per row (0 = straight down)
    lean: float
    width: float

    def x_at(self, y: float) -> float:
        return self.x + self.lean * y


def lanes(dark: np.ndarray, count: Optional[int] = None) -> LaneFit:
    """An evenly spaced comb (pitch and offset) fitted to the lane profile, as the Mac app fits it.

    The profile is log(1 + the darkest value in each column), so faint lanes weigh nearly as much as saturated ones and
    a strong/weak pattern (load and pellet pairs) doesn't pull the pitch to twice the real spacing. With count the comb
    has exactly that many teeth; without it, the pitch comes from the first autocorrelation peak of the lane mask."""
    h, w = dark.shape
    # nothing to find in an image too narrow to hold lanes, or when asked for fewer than two (a comb needs two teeth)
    if w < 20 or h < 1 or (count is not None and count < 2):
        return LaneFit()
    colmax = np.maximum(_smooth2d(dark, 2).max(axis=0), 0)
    prof = _smooth(np.log1p(colmax), 3)
    return _fit_comb(prof, colmax > np.float32(0.15) * colmax.max(), count)


def lanes_in_all(darks: list[np.ndarray], count: Optional[int] = None, columns: Optional[tuple[int, int]] = None) -> LaneFit:
    """Several gels that sit on the same lanes (the two channels of one scan, say), each a signal map as wide as the others:
    lanes fitted to all of them at once (Find Lanes).

    The bands themselves say where the lanes are (_marks): each is as wide as its lane, and their middles are whole steps
    apart whatever is loaded where. A picture with too few bands for that goes by its columns' darkness
    (_lanes_by_profile). Without a count the lanes run from the first that shows to the last, and nothing is returned when
    none are clear; with one, lanes are added where the picture has room for them, never leaving out one that shows while
    there are lanes to spare. columns: look only at these columns (first, and one past the last); the lanes are still given
    in the whole picture's columns."""
    darks = [np.asarray(d, dtype=np.float32) for d in darks]
    if not darks or any(d.shape[1] != darks[0].shape[1] or d.shape[0] < 1 for d in darks):
        return LaneFit()
    if columns is not None and tuple(columns) != (0, darks[0].shape[1]):
        a = max(0, columns[0])
        fit = lanes_in_all([d[:, a:max(a, columns[1])] for d in darks], count)
        fit.centers = [c + float(a) for c in fit.centers]
        return fit
    w = darks[0].shape[1]
    if w < 40 or (count is not None and count < 2):
        return LaneFit()
    # the narrowest lanes looked for are 20 px apart
    if count is not None and (w - 1) / (count - 1) < 20:
        return LaneFit()
    return _lanes_by_marks(darks, count) or _lanes_by_profile(darks, count)


# -- lanes from the bands that show


class _Mark(NamedTuple):
    """A band's piece of one lane in a map about 1000 columns wide: where its middle is, how wide it is, how many rows it
    goes on for and how far it stands above what counts as a mark (1)."""
    x: float
    y: float
    width: float
    rows: float
    height: float


class _MarkedLanes(NamedTuple):
    """Lanes the marks stand in: lane k's middle is at first + k × pitch half way down, all leaning by slant columns a row."""
    pitch: float
    first: float
    slant: float
    #: the usual width of a mark
    width: float
    #: 1 when every mark is in the middle of a lane, near 0 when they are anywhere
    fit: float
    #: fit × √(how many marks count, each lane's weighing less the more there are): what tells it from chance
    sure: float

    def is_worse(self, o: "_MarkedLanes") -> bool:
        """Past chance, how well the marks fit counts; short of it, how far from chance they are."""
        a, b = self.sure >= 3, o.sure >= 3
        if a != b:
            return b
        return self.fit < o.fit if a else self.sure < o.sure


def _best_marked(found: list) -> Optional[_MarkedLanes]:
    best = None
    for f in found:
        if f is not None and (best is None or best.is_worse(f)):
            best = f
    return best


def _shrunk(m: np.ndarray, g: int) -> np.ndarray:
    """Averages blocks of g × g pixels."""
    if g <= 1:
        return m
    k = min(g, m.shape[0])
    h, w = m.shape[0] // k, m.shape[1] // g
    m = m[:h * k, :w * g]
    rows = sum(m[i::k] for i in range(1, k)) + m[0::k] if k > 1 else m
    return (sum(rows[:, i::g] for i in range(1, g)) + rows[:, 0::g]) * np.float32(1 / (g * k))


def _opened(s: np.ndarray, r: int, axis: int) -> np.ndarray:
    """The lowest of each value's r neighbours either side, then the highest of those: what is narrower than that goes."""
    low = minimum_filter1d(s, 2 * r + 1, axis=axis, mode="constant", cval=np.inf)
    return maximum_filter1d(low, 2 * r + 1, axis=axis, mode="constant", cval=-np.inf)


def _marks(dark: np.ndarray) -> list[_Mark]:
    """The marks of a map about 1000 columns wide: what stands out from the rows above and below it (so neither the
    membrane's edge and unevenness nor a lane's smear counts), is wider than a speck of dust, and goes on for three rows
    or more."""
    h, w = dark.shape
    if h < 5 or w < 20:
        return []
    s = _smooth2d(dark, 1.5)
    s = _opened(np.maximum(0, s - _opened(s, min(30, (h - 1) // 2), 0)), 4, 1)
    # what counts as a mark: well above the picture's own grain
    some = s.ravel()[::7]
    some = np.sort(some[some > 0])
    n = len(some)
    if n <= 20:
        return []
    middle, low, high = some[n // 2], some[n // 10], some[n - 1 - n // 500]
    enough = max(middle + 4 * (middle - low), np.float32(0.004) * high)

    # The peaks of every row at once: the rows one after another, a 0 either side of each (so a mark at the edge is a peak
    # too) and between two rows a wall no peak looks over.
    rows = np.nonzero(s.max(axis=1) > enough)[0]
    if len(rows) == 0:
        return []
    flat = np.zeros((len(rows), w + 3), dtype=np.float64)
    flat[:, 0] = np.inf
    flat[:, 2:w + 2] = s[rows]
    flat = np.append(flat.ravel(), np.inf)
    at, _ = find_peaks(flat, height=float(enough))
    at = at[np.isfinite(flat[at])]
    prominence, left, right = peak_prominences(flat, at)
    ok = (prominence >= 0.5 * flat[at]) & (prominence >= 0.7 * float(enough))
    at, prominence, left, right = at[ok], prominence[ok], left[ok], right[ok]
    if len(at) == 0:
        return []
    _, _, l, r = peak_widths(flat, at, rel_height=0.5, prominence_data=(prominence, left, right))
    row = at // (w + 3)
    x = (l + r) / 2 - row * (w + 3) - 2
    where = rows[row].tolist()
    xs, widths, heights = x.tolist(), (r - l).tolist(), (flat[at] / float(enough)).tolist()

    out: list[_Mark] = []

    def close(m: list) -> None:
        k = m[3]
        if k >= 3:
            out.append(_Mark(m[0] / k, m[1] / k, m[2] / k, float(k), m[4]))

    # each goes on from the nearest mark of the row above. An open mark: x, y and width added up over its rows, the rows,
    # the greatest height, and the last x.
    opened: list[list] = []
    i, total, last_row = 0, len(where), -2
    while i < total:
        y, j = where[i], i
        while j < total and where[j] == y:
            j += 1
        if y != last_row + 1:   # a row without marks ends them all
            for o in opened:
                close(o)
            opened = []
        order = sorted(range(i, j), key=xs.__getitem__)
        places = [xs[k] for k in order]
        taken: set[int] = set()
        following = []
        for o in opened:
            last, pick, off = o[5], -1, 5.0
            q = bisect_left(places, last - 5)
            while q < len(places) and places[q] < last + 5:
                k, d = order[q], abs(places[q] - last)
                if k not in taken and (d < off or (d == off and pick > k)):
                    pick, off = k, d
                q += 1
            if pick < 0:
                close(o)
                continue
            taken.add(pick)
            following.append([o[0] + xs[pick], o[1] + y, o[2] + widths[pick], o[3] + 1, max(o[4], heights[pick]), xs[pick]])
        following.extend([xs[k], float(y), widths[k], 1, heights[k], xs[k]] for k in range(i, j) if k not in taken)
        opened, last_row, i = following, y, j
    for o in opened:
        close(o)
    return out


def _lanes_through(marks: list[_Mark], w: float, h: float, widest: float = math.inf) -> Optional[_MarkedLanes]:
    """Evenly spaced lanes, all leaning alike, that the marks of a w × h map stand in the middle of. The spacing is between
    one and four and a half times the usual width of a mark, and the widest that fits: half of it, or a third, would fit
    as well."""
    if len(marks) < 4:
        return None
    m = np.array(marks, dtype=np.float64)
    rows = np.minimum(8, m[:, 3])
    by_width = np.argsort(m[:, 2], kind="stable")
    seen, total = np.cumsum(rows[by_width]), float(rows.sum())
    # the usual width: bands may be fewer than specks, or in pieces, so a few answers are tried
    usuals = []
    for share in (0.5, 0.65, 0.8, 0.9):
        i = int(np.argmax(seen >= share * total))
        usuals.append(float(m[by_width[i], 2]))
    return _best_marked([_lanes_of_width(m, u, w, h, widest) for u in dict.fromkeys(usuals)])


def _lanes_of_width(m: np.ndarray, usual: float, w: float, h: float, widest: float) -> Optional[_MarkedLanes]:
    """_lanes_through for marks about `usual` wide."""
    m = m[(m[:, 2] > 0.5 * usual) & (m[:, 2] < 1.7 * usual)]
    low, high = max(12.0, 1.05 * usual), min(4.5 * usual, w / 3, widest)
    if len(m) < 4 or not low < high:
        return None
    rows = np.minimum(8, m[:, 3])
    # a mark counts by its rows, its height and how usual its width is; one of many in its lane (a ladder's) counts less
    own = (1 - np.minimum(1, np.abs(np.log(m[:, 2] / usual)) / 0.8)) * rows * np.minimum(1, m[:, 4] / 3)

    def placed(slant: float) -> tuple[np.ndarray, np.ndarray]:
        x = m[:, 0] - slant * (m[:, 1] - h / 2)
        order = np.argsort(x, kind="stable")
        s = x[order]
        upto = np.concatenate(([0.0], np.cumsum(rows[order])))
        beside = upto[np.searchsorted(s, x + 0.4 * usual, "left")] - upto[np.searchsorted(s, x - 0.4 * usual, "right")]
        return x, own / beside ** 0.75

    def fit(q: tuple[np.ndarray, np.ndarray], pitches: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        a = 2 * math.pi * q[0][None, :] / pitches[:, None]
        c, s, total = np.cos(a) @ q[1], np.sin(a) @ q[1], float(q[1].sum())
        return np.sqrt(c * c + s * s) / total if total > 0 else np.zeros(len(pitches)), np.arctan2(s, c)

    pitches = []
    p = low
    while p <= high:
        pitches.append(p)
        p *= 1.004
    ps = np.array(pitches)
    slants = [0.03 * i for i in range(-4, 5)]
    tried = np.array([fit(placed(s), ps)[0] - 0.3 * abs(s) for s in slants])
    # the widest that fits nearly as well as the best, then the best of those about as wide
    near = np.nonzero((tried >= 0.9 * tried.max()).any(axis=0))[0]
    if len(near) == 0:
        return None
    wide = ps[near[-1]]
    about = np.where((ps > 0.8 * wide) & (ps <= wide), tried, -np.inf)
    i, k = np.unravel_index(int(np.argmax(about)), about.shape)
    slants = [slants[i] + 0.005 * j for j in range(-6, 7)]
    ps = ps[k] * (1 + 0.001 * np.arange(-20, 21))
    tried = np.array([fit(placed(s), ps)[0] - 0.3 * abs(s) for s in slants])
    i, k = np.unravel_index(int(np.argmax(tried)), tried.shape)
    slant, pitch = slants[i], float(ps[k])
    q = placed(slant)
    f, phase = fit(q, np.array([pitch]))
    total, squares = float(q[1].sum()), float((q[1] ** 2).sum())
    if squares <= 0:
        return None
    return _MarkedLanes(pitch, float(phase[0]) / (2 * math.pi) * pitch, slant, usual, float(f[0]),
                        float(f[0]) * total / math.sqrt(squares))


def _pictured(darks: list[np.ndarray]) -> tuple[float, float]:
    """The first and last column with a picture in them, in all the maps: beside a membrane the scan is below its background
    from top to bottom."""
    w = darks[0].shape[1]
    a, b = w, 0
    for d in darks:
        lit = np.count_nonzero(d > 0, axis=0) * 50 > d.shape[0]
        five = np.nonzero(lit[:-4] & lit[1:-3] & lit[2:-2] & lit[3:-1] & lit[4:])[0]   # dust alone isn't a picture
        if len(five):
            a, b = min(a, int(five[0])), max(b, int(five[-1]) + 4)
    return (float(a), float(b)) if a < b else (0.0, float(w - 1))


def _lanes_by_marks(darks: list[np.ndarray], count: Optional[int]) -> Optional[LaneFit]:
    """lanes_in_all from the marks: None when there are too few, or when they could stand where they do by chance."""
    g = max(1, darks[0].shape[1] // 1000)
    maps = [_shrunk(d, g) for d in darks]
    each = [_marks(m) for m in maps]
    w = float(maps[0].shape[1])
    left, right = _pictured(maps)
    # the lanes asked for have to fit in the picture
    widest = (right - left) / (count - 0.4) if count is not None else math.inf
    # whichever shows them best leads: one gel, or all together
    found = [_lanes_through(ms, w, float(m.shape[0]), widest) for m, ms in zip(maps, each)]
    if len(each) > 1:
        found.insert(0, _lanes_through([k for ms in each for k in ms], w, float(maps[0].shape[0]), widest))
    c = _best_marked(found)
    if c is None:
        return None

    # the lanes that show: a mark about as wide as usual, clear of the grain, in the middle of one
    shown: dict[int, float] = {}
    for d, ms in zip(maps, each):
        for m in ms:
            if not (0.55 * c.width < m.width < 1.6 * c.width and m.rows >= 4):
                continue
            at = (m.x - c.slant * (m.y - d.shape[0] / 2) - c.first) / c.pitch
            k = sround(at)
            off = abs(at - k) / 0.25
            if off < 1:
                shown[int(k)] = shown.get(int(k), 0.0) + min(10, m.rows) * min(1, m.height / 3) * (1 - off * off)
    # (the first and the last need half a clear band: a stray mark, or the membrane's edge, would add a lane there)
    shown = {k: v for k, v in shown.items() if v >= 2}
    ends = [k for k, v in shown.items() if v >= 5]
    if not ends or len(shown) < 4:
        return None
    a, b = min(ends), max(ends)
    shown = {k: v for k, v in shown.items() if a <= k <= b}
    full = len(shown) / (b - a + 1)
    clear = (c.sure >= 3 and full >= 0.5) or (c.fit >= 0.85 and full == 1)
    # the number asked for makes up for some doubt, when that many lanes take up most of the picture
    likely = (count is not None and c.sure >= 2.4 and (full >= 0.7 or (c.fit >= 0.8 and full >= 0.45))
              and count * c.pitch >= 0.6 * (right - left))
    if not (clear or likely):
        return None

    if count is not None:
        # too many: the end that shows least goes. Too few: the next one goes where the picture has more room for it.
        while b - a + 1 > count:
            if shown.get(a, 0.0) < shown.get(b, 0.0):
                a += 1
            else:
                b -= 1
        while b - a + 1 < count:
            before, after = c.first + (a - 1) * c.pitch - left, right - (c.first + (b + 1) * c.pitch)
            if max(before, after) < 0.2 * c.pitch:
                return None
            if before > after:
                a -= 1
            else:
                b += 1
    return LaneFit([sround(((c.first + k * c.pitch) * g + (g - 1) / 2) * 10) / 10 for k in range(a, b + 1)],
                   sround(min(1.15 * c.width, 0.9 * c.pitch) * g), sround(c.pitch * g * 100) / 100)


# -- lanes from the columns' darkness


def _lanes_by_profile(darks: list[np.ndarray], count: Optional[int]) -> LaneFit:
    """Each gel gives a profile across the lanes: each column's mean darkness, every pixel capped a little above the gel's
    background, so a lane's one faint band counts, and a speck of dust or a ladder's very dark bands not much more. It is
    put on one scale (0 at the gaps, the 20th percentile, 1 at the lanes, the 90th, capped at 2). The gel whose lanes
    repeat most clearly leads, and where the comb sits is fitted to every gel's profile, each weighted by how clearly its
    lanes repeat. The spacing comes from the lanes that show (_spacing), else from the profile's shortest clear repeat: at
    least 0.6 of the strongest, so a repeat of every second or fourth lane, which a scan can show as strongly, isn't taken
    for the lanes."""
    w = darks[0].shape[1]
    profiles, repeats = [], []   # repeats: (lag, strength)
    for d in darks:
        c = _capped_columns(_smooth2d(_fewer_rows(d), 2))
        if c is None:
            continue
        s = np.sort(c)
        lo, hi = s[int((w - 1) * 0.2)], s[int((w - 1) * 0.9)]
        if not hi > lo:
            continue
        n = np.clip((c - lo) / (hi - lo), 0, 2)
        profiles.append(n)
        # the lanes' repeat: high-passed so the gel's overall shape doesn't count
        hp = (_smooth(n, 3) - _smooth(n, 40)).astype(np.float64)
        ac = _autocorrelation(hp - hp.mean())
        i = np.arange(20, max(21, min(len(ac) - 1, w // 2)))
        peaks = i[(ac[i] > 0) & (ac[i] > ac[i - 1]) & (ac[i] >= ac[i + 1])] if ac[0] > 0 else []
        if len(peaks) == 0:
            repeats.append((0, 0.0))
            continue
        lag = int(peaks[np.argmax(ac[peaks] >= 0.6 * ac[peaks].max())])
        repeats.append((lag, float(ac[lag])))
    if not profiles:
        return LaneFit()
    lead = max(repeats, key=lambda r: r[1])
    if not lead[1] > 0.35:   # grain and dust stay under 0.3
        return LaneFit()
    # one profile to place the comb on: each gel's, weighted by how clearly its lanes repeat
    weights = [np.float32(max(s, 0.0) ** 2) for _, s in repeats]
    total = sum(weights)
    prof = _smooth(sum(n * (k / total) for n, k in zip(profiles, weights)), 3)
    known = (_spacing(prof) or float(lead[0])) if count is None else None
    return _fit_comb(prof, prof > np.float32(0.35), count, known, 20.0, max(1, w // 1000))


def _fewer_rows(m: np.ndarray) -> np.ndarray:
    """A tall map averaged down to 1000 to 2000 rows (lanes are told apart across the columns, which all stay); others as they are."""
    f = m.shape[0] // 1000
    if f < 2:
        return m
    h = m.shape[0] // f
    share = np.float32(1 / f)
    out = m[0:h * f:f] * share
    for i in range(1, f):
        out += m[i:h * f:f] * share
    return out


def _capped_columns(m: np.ndarray) -> Optional[np.ndarray]:
    """Each column's mean, every pixel capped at four times the map's 84th percentile (about one spread of its noise, the
    lower half of which is 0) or 2 % of its peak. None for an empty map."""
    peak = m.max()
    if not (peak > 0 and np.isfinite(peak)):
        return None
    hist = np.bincount((np.maximum(0, m) / peak * np.float32(65535)).astype(np.int64).ravel(), minlength=65536)
    level = min(int(np.argmax(np.cumsum(hist) >= 0.84 * m.size)), 65535)
    cap = max(np.float32(4 * level) / np.float32(65535), np.float32(0.02)) * peak
    return np.minimum(cap, m).sum(axis=0) / np.float32(m.shape[0])


def _spacing(prof: np.ndarray) -> Optional[float]:
    """The lanes' spacing from the lanes that show in prof: the one near the closest neighbours' that puts them all on whole
    steps, so lanes loaded in groups with empty ones between still give the spacing of one lane. None with fewer than four
    lanes, or when they don't sit on even steps."""
    edges = np.flatnonzero(np.diff(np.concatenate(([0], (prof > np.float32(0.35)).astype(np.int8), [0]))))
    start, stop = edges[0::2], edges[1::2]
    centers, widths = (start + stop - 1) / 2, (stop - start).astype(np.float64)
    usual = float(np.median(widths)) if len(widths) else 0.0
    ok = (widths > 0.5 * usual) & (widths < 1.6 * usual)   # not a speck, nor two lanes run together
    centers = centers[ok]
    if len(centers) < 4:
        return None
    steps = np.sort(np.diff(centers))
    near = float(steps[len(steps) // 4])
    lo, hi = max(20.0, 0.8 * near), 1.2 * near
    if hi < lo:
        return None
    pitches = lo + 0.25 * np.arange(int((hi - lo) / 0.25) + 1)
    a = 2 * math.pi * centers[None, :] / pitches[:, None]
    fit = np.sqrt(np.cos(a).sum(axis=1) ** 2 + np.sin(a).sum(axis=1) ** 2) / len(centers)   # 1: every lane on a whole step
    i = int(np.argmax(fit))
    return float(pitches[i]) if fit[i] > 0.85 and usual < 0.95 * pitches[i] else None


def _fit_comb(prof: np.ndarray, on: np.ndarray, count: Optional[int], known: Optional[float] = None, min_pitch: float = 40.0,
              every: int = 1) -> LaneFit:
    """An evenly spaced comb fitted to a lane profile (prof, high in lanes) and its lane/gap mask (on). known: the lanes'
    repeat when it is known already (else it comes from the mask's autocorrelation); min_pitch: the narrowest lane spacing
    tried when count is given. every: on a wide picture, try every so many combs first, then all of those around the best."""
    w = len(prof)
    if count is not None:
        pitches = _steps(min_pitch, (w - 1) / (count - 1), 0.25)
    else:
        lag = known
        if lag is None:
            m = _smooth(on.astype(np.float32), 3).astype(np.float64)
            ac = _autocorrelation(m - m.mean())
            lo, hi = min(20, w), max(20, min(w, w // 2))
            peaks, _ = find_peaks(ac[lo:hi], height=0.15, prominence=0.1) if hi > lo else (np.array([], int), {})
            lag = float(peaks[0] + 20) if len(peaks) else w / 4
        pitches = _steps(0.9 * lag, 1.1 * lag, 0.25)

    best = (-math.inf, 0.0, 0.0)   # score, pitch, offset

    def attempt(p: float, step: float, near: Optional[tuple[float, float]] = None) -> None:
        """Tries the comb of pitch p at the offsets step apart, those within near only when it is given."""
        nonlocal best
        n = count if count is not None else int((w - 1) / p) + 1
        end = (w - 1) - (n - 1) * p if count is not None else p
        offsets = _steps(max(0.0, near[0] if near else 0.0), min(end, near[1] if near else end), step)
        if n < 2 or offsets.size == 0:
            return
        # one row for each tooth, so they are added up tooth by tooth
        teeth = offsets[None, :] + (p * np.arange(n, dtype=np.float64))[:, None]
        valid = teeth < w - 1           # the comb stops at the image's right edge
        n_c = valid.sum(axis=0)
        n_g = n_c - valid[0]
        sum_c = np.where(valid, _interp(prof, teeth), 0.0).sum(axis=0)
        sum_g = np.where(valid[1:], _interp(prof, teeth[1:] - p / 2), 0.0).sum(axis=0)
        ok = (n_c >= 2) & (n_g >= 1)
        if not ok.any():
            return
        # contrast between lane centres and gaps, normalised so the number of teeth alone can't win
        score = np.where(ok, sum_c / np.maximum(n_c, 1) - sum_g / np.maximum(n_g, 1), -np.inf)
        i = int(np.argmax(score))      # the first of equal maxima, as the Mac app takes it
        if score[i] > best[0]:
            best = (float(score[i]), p, float(offsets[i]))

    for p in pitches[::every]:
        attempt(float(p), float(every))
    if every > 1 and best[1] > 0:
        _, p0, o0 = best
        reach = 2.0 * every
        for p in pitches[np.abs(pitches - p0) <= 0.25 * reach]:
            attempt(float(p), 1.0, (o0 - 2 * reach, o0 + 2 * reach))
    _, pitch, offset = best
    if pitch <= 0:
        return LaneFit()

    if count is not None:
        teeth = [offset + pitch * i for i in range(count)]
    else:
        teeth = _steps(offset, w - 1, pitch).tolist()
        vals = _interp(prof, np.array(teeth)) if teeth else np.array([])
        med = float(np.median(vals)) if len(vals) else 0.0
        if known is not None:
            # the lanes run from the first tooth that shows to the last; one between them is a lane however faint (an empty one too)
            shows = np.nonzero(vals > min(0.6 * med, 0.25))[0]
            teeth = teeth[shows[0]:shows[-1] + 1] if len(shows) else []
        else:
            teeth = [t for t, v in zip(teeth, vals) if v > 0.6 * med]

    widths = []
    for c in teeth:
        lo, hi = max(0, int(c - pitch / 2)), min(w, int(c + pitch / 2))
        idx = np.nonzero(on[lo:hi])[0] if lo < hi else []
        if len(idx):
            widths.append(float(idx[-1] - idx[0] + 1))
    width = float(np.median(widths)) if widths else 0.8 * pitch
    return LaneFit([sround(float(t) * 10) / 10 for t in teeth], sround(min(width, 0.9 * pitch)),
                   sround(pitch * 100) / 100)


# -- bands along a lane


def span_means(dark: np.ndarray, ys: np.ndarray, x0: np.ndarray, x1: np.ndarray) -> np.ndarray:
    """The mean of columns x0 to x1 (not included) of each row in ys: 0 where there are none."""
    n = x1 - x0
    most = int(n.max()) if len(n) else 0
    if most <= 0:
        return np.zeros(len(ys), dtype=np.float32)
    x = np.clip(x0[:, None] + np.arange(most)[None, :], 0, dark.shape[1] - 1)
    added = np.cumsum(dark[ys[:, None], x], axis=1, dtype=np.float32)   # one after another in single precision, as the Mac does
    some = np.maximum(n, 1)
    return np.where(n > 0, added[np.arange(len(ys)), some - 1] / some.astype(np.float32), np.float32(0))


def _lane_rows(dark: np.ndarray, center: float, width: float, lean: float) -> Optional[np.ndarray]:
    """The mean over the central half of a lane, row by row (0 where a leaning lane has left the image). None for a lane
    that is outside it altogether."""
    if not (math.isfinite(center) and math.isfinite(width) and math.isfinite(lean)):
        return None
    dark = np.asarray(dark, dtype=np.float32)
    h, w = dark.shape
    if lean != 0:
        ys = np.arange(h)
        c = center + lean * ys
        return span_means(dark, ys, np.maximum(0, (c - width * 0.25).astype(np.int64)),
                          np.minimum(w, (c + width * 0.25).astype(np.int64) + 1))
    x0, x1 = max(0, int(center - width * 0.25)), min(w, int(center + width * 0.25) + 1)
    if x0 >= x1:
        return None
    return np.cumsum(dark[:, x0:x1], axis=1, dtype=np.float32)[:, -1] / np.float32(x1 - x0)


def lane_profile(dark: np.ndarray, center: float, width: float, lean: float = 0.0) -> np.ndarray:
    """The vertical profile of one lane: the mean over its central half, smoothed (sigma 2 px). lean: how many columns the
    lane moves right per row, center being its centre at row 0; 0 for a lane that runs straight down."""
    rows = _lane_rows(dark, center, width, lean)
    return np.zeros(dark.shape[0], dtype=np.float32) if rows is None else _smooth(rows, 2)


def lane_grain(dark: np.ndarray, center: float, width: float, lean: float = 0.0) -> float:
    """The spread of lane_profile's grain: from how much neighbouring rows of the lane differ, which bands and smears hardly
    change."""
    rows = _lane_rows(dark, center, width, lean) if dark.shape[0] > 10 else None
    if rows is None:
        return 0.0
    return float(np.median(np.abs(np.diff(rows)).astype(np.float64))) / 0.6745 / math.sqrt(2) * 0.376   # 0.376: what a 2-row blur leaves of it


def bands(dark: np.ndarray, center: float, width: float, rel_prominence: float = 0.15, lean: float = 0.0) -> list[DetectedBand]:
    """Bands along a lane: peaks at least rel_prominence of the lane's maximum high and 12 px apart. lean: see lane_profile."""
    prof = lane_profile(dark, center, width, lean)
    top = prof.max() if prof.size else 0.0
    if top <= 0:
        return []
    peaks, props = find_peaks(prof, prominence=float(np.float32(rel_prominence) * top), distance=12)
    return [DetectedBand(sround(c), sround((r - l) * 10) / 10, sround(float(pr) * 10) / 10)
            for (l, r, c), pr in zip(_half_max_center(prof, peaks, props), props.get("prominences", []))]


# ---------------------------------------------------------------------------------------------------- signal helpers


def _kernel(sigma: float) -> np.ndarray:
    r = int(4 * sigma + 0.5)
    k = np.array([math.exp(-0.5 * (i * i) / (sigma * sigma)) for i in range(-r, r + 1)], dtype=np.float32)
    return k / np.cumsum(k, dtype=np.float32)[-1]


def _smooth(x: np.ndarray, sigma: float) -> np.ndarray:
    """gaussian_filter1d (mode reflect, truncate 4) in single precision, added up in the Mac app's order."""
    x = np.asarray(x, dtype=np.float32)
    n = len(x)
    if n <= 1:
        return x
    k = _kernel(sigma)
    wide = np.pad(x, len(k) // 2, mode="symmetric")
    out = np.zeros(n, dtype=np.float32)
    for j, v in enumerate(k):
        out += v * wide[j:j + n]
    return out


def _smooth2d(img: np.ndarray, sigma: float) -> np.ndarray:
    """gaussian_filter as _smooth does it, across and then down. A strip of rows at a time, so it stays in the cache."""
    img = np.asarray(img, dtype=np.float32)
    h, w = img.shape
    k = _kernel(sigma)
    r = len(k) // 2
    across = np.zeros((h, w), dtype=np.float32)
    out = np.zeros((h, w), dtype=np.float32)
    strip = max(1, 65536 // max(w, 1))
    part = np.empty((strip, w), dtype=np.float32)
    for y in range(0, h, strip):
        wide = np.pad(img[y:y + strip], ((0, 0), (r, r)), mode="symmetric")
        t = part[:len(wide)]
        for j, v in enumerate(k):
            np.multiply(wide[:, j:j + w], v, out=t)
            across[y:y + strip] += t
    rows = np.pad(np.arange(h), r, mode="symmetric")
    for y in range(0, h, strip):
        n = min(strip, h - y)
        inside = y >= r and y + n + r <= h
        wide = across[y - r:y + n + r] if inside else across[rows[y:y + n + 2 * r]]
        t = part[:n]
        for j, v in enumerate(k):
            np.multiply(wide[j:j + n], v, out=t)
            out[y:y + n] += t
    return out


def _steps(start: float, stop: float, step: float) -> np.ndarray:
    """start, start + step, ... up to stop, which is left out."""
    return start + step * np.arange(max(0, math.ceil((stop - start) / step)), dtype=np.float64)


def _interp(prof: np.ndarray, x: np.ndarray) -> np.ndarray:
    """prof at fractional places, held at the ends (numpy.interp, worked out as the Mac app does)."""
    last = len(prof) - 1
    i = np.clip(x.astype(np.int64), 0, max(last - 1, 0))
    f = np.clip(x - i, 0.0, 1.0)
    p = prof.astype(np.float64)
    return p[i] * (1 - f) + p[np.minimum(i + 1, last)] * f


def _autocorrelation(m: np.ndarray) -> np.ndarray:
    ac = np.correlate(m, m, mode="full")[len(m) - 1:]
    return ac / ac[0] if ac[0] != 0 else ac
