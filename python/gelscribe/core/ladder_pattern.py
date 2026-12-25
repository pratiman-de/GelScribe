"""Recognising a known ladder by its whole pattern. Handing out sizes from the top is right only when every band is found; one
missed band shifts every size below it. Where a ladder's bands always run in the same pattern, that pattern is laid over the
lane instead, stretched and bent a little to fit, and each size goes to the band standing where it should."""
from __future__ import annotations

import math
from bisect import bisect_left
from dataclasses import dataclass, field
from typing import NamedTuple, Optional

import numpy as np

from . import detect
from .detect import LaneLine
from .model import sround


class Peak:
    """A peak of the lane: its row and how far it stands out, 1 being the usual strong band."""
    __slots__ = ("y", "height", "clear")

    def __init__(self, y: float, height: float):
        self.y, self.height = y, height
        #: from 0 (nothing much) to 1 (the usual strong band or more)
        self.clear = min(1.0, max(0.0, 1 + math.log10(max(height, 1e-4)) / 2.5))


class Fit(NamedTuple):
    #: the row of each protein found, by index
    rows: dict
    #: where the proteins it didn't find should stand, for those inside the rows looked at
    due: dict
    score: float
    #: how many proteins the rows should show, a weak one counting half: the score of a flawless fit
    shown: float
    #: how far the bands stand from the pattern, as a share of the distance between the top band and the 25 kDa one
    misfit: float


@dataclass
class LadderPattern:
    """Where a ladder's bands stand in relation to each other."""
    #: each protein's place down the lane, top to bottom, in any unit: only the proportions count
    places: list
    #: the proteins that often scan much weaker than the rest (a dye the scanner hardly sees), by index
    weak: set = field(default_factory=set)

    def fit(self, peaks: list, rows: tuple[float, float], first: int = 0) -> Optional[Fit]:
        """The best way to lay the pattern over peaks (top to bottom), or None when none is clearly right. rows: the rows
        looked at; a protein that would stand outside them isn't missed. first: the first protein this gel can have."""
        places, n = self.places, len(self.places)
        if n - first < 5 or len(peaks) < 5:
            return None
        best, others = None, []
        ys = [p.y for p in peaks]
        # the clearest dozen: some of the ladder's strong bands are among them
        strong = sorted((i for i in range(len(peaks)) if peaks[i].height >= 0.15), key=lambda i: -peaks[i].height)[:12]
        for i in range(first, n - 2):
            for j in range(i + 2, n):
                if i in self.weak or j in self.weak:
                    continue
                for a in strong:
                    for b in strong:
                        scale = (ys[b] - ys[a]) / (places[j] - places[i])
                        if scale < 60:
                            continue
                        f = self._settle(peaks, ys, (ys[a] - scale * places[i], scale, 0.0), rows, first)
                        if f is None:
                            continue
                        if best is None or f.score > best.score:
                            best = f
                        others.append(f)
        if best is None or len(best.rows) < 5 or best.misfit >= 0.02 or best.score < 0.6 * best.shown:
            return None
        # another way to name the same bands that is nearly as good: not clear
        rival = -math.inf
        for o in others:
            same = sum(1 for k, y in best.rows.items() if k in o.rows and abs(o.rows[k] - y) < 6)
            if same < min(len(best.rows), len(o.rows)) - 2:
                rival = max(rival, o.score)
        return best if best.score - rival >= 1 else None

    def _settle(self, peaks: list, ys: list, c: tuple, rows: tuple[float, float], first: int) -> Optional[Fit]:
        """Takes the peaks nearest the pattern as laid by c (row = c0 + c1 t + c2 t²), fits it to them again, and scores the
        result."""
        places, n = self.places, len(self.places)
        found = [-1] * n
        owner = [-1] * len(peaks)
        for pass_ in range(4):
            reach = (0.07 if pass_ == 0 else 0.045) * c[1]
            at = [c[0] + (c[1] + c[2] * t) * t for t in places]
            taken = [-1] * n
            owner = [-1] * len(peaks)
            count = 0
            for k in range(first, n):
                # the clearest peak near its place, a near one before a far one
                y = at[k]
                pick, most = -1, -math.inf
                i = bisect_left(ys, y - reach - 1)
                while i < len(ys) and ys[i] <= y + reach + 1:
                    if abs(ys[i] - y) <= reach:
                        off = (ys[i] - y) / reach
                        worth = peaks[i].clear - 0.6 * off * off
                        if worth > most:
                            most, pick = worth, i
                    i += 1
                if pick < 0:
                    continue
                # a peak stands for one protein: the one whose place is nearer
                if owner[pick] >= 0:
                    if not abs(at[owner[pick]] - ys[pick]) > abs(y - ys[pick]):
                        continue
                    taken[owner[pick]] = -1
                    count -= 1
                taken[k] = pick
                owner[pick] = k
                count += 1
            if count < 4:
                return None
            if taken == found:
                break
            found = taken
            c = _bent([(places[k], ys[found[k]], max(0.15, min(1.0, peaks[found[k]].height)))
                       for k in range(first, n) if found[k] >= 0])
            if c is None or c[1] < 60:
                return None
        # no gel squeezes one end of the pattern to a fraction of the other
        low, high = c[1] + 2 * c[2] * places[first], c[1] + 2 * c[2] * places[n - 1]
        if not (low > 0 and high > 0 and max(low, high) / min(low, high) < 1.8):
            return None
        at = [c[0] + (c[1] + c[2] * t) * t for t in places]
        score = off = shown = 0.0
        count, out, due = 0, {}, {}
        for k in range(first, n):
            y, weak = at[k], k in self.weak
            seen = rows[0] + 4 < y < rows[1] - 4
            if seen or found[k] >= 0:
                shown += 0.5 if weak else 1
            if found[k] >= 0:
                p = peaks[found[k]]
                out[k] = p.y
                off += ((p.y - y) / c[1]) ** 2
                count += 1
                # a weak protein's peak may be next to nothing; a normal one that is, is doubtful
                score += 0.5 + 0.3 * min(1, p.height * 4) if weak else min(1, 0.25 + p.height * 2.5)
            elif seen:
                due[k] = y
                score -= 0.4 if weak else 1.5
        misfit = math.sqrt(off / max(count, 1))
        top, end = at[first] - 0.04 * c[1], at[n - 1] + 0.04 * c[1]
        for i, p in enumerate(peaks):
            if owner[i] < 0:
                # a strong band the pattern has no protein for: below the last one runs the dye front
                score -= (1.2 if p.y <= top else 0.3 if p.y > end else 1.5) * min(1, max(0, p.height - 0.1) * 1.5)
        score -= (misfit / 0.012) ** 2
        return Fit(out, due, score, shown, misfit)


#: PageRuler Prestained (26616): the mean of scanned blots of NuPAGE Bis-Tris gels in MES, scaled to 0 for the top band and 1
#: for the 25 kDa one. Other gels bend the pattern, which the fit allows for.
PAGERULER_PRESTAINED = LadderPattern([0, 0.071, 0.204, 0.342, 0.505, 0.665, 0.853, 1, 1.263, 1.541], {3, 9})


def of(preset_id: str) -> Optional[LadderPattern]:
    return PAGERULER_PRESTAINED if preset_id == "thermo-pageruler-prestained" else None


def _bent(v: list) -> Optional[tuple]:
    """Weighted least squares of y = c0 + c1 t + c2 t², held near a straight line when few bands say otherwise."""
    tm, hold = 0.7, 0.01
    m = [[0.0] * 4 for _ in range(3)]
    for t, y, w in v:
        f = (1.0, t - tm, (t - tm) * (t - tm))
        for r in range(3):
            for q in range(3):
                m[r][q] += w * f[r] * f[q]
            m[r][3] += w * f[r] * y
    m[2][2] += hold
    for r in range(3):
        p = max(range(r, 3), key=lambda i: abs(m[i][r]))
        if abs(m[p][r]) <= 1e-9:
            return None
        m[r], m[p] = m[p], m[r]
        for q in range(3):
            if q != r:
                k = m[q][r] / m[r][r]
                for z in range(r, 4):
                    m[q][z] -= k * m[r][z]
    a, b, d = m[0][3] / m[0][0], m[1][3] / m[1][1], m[2][3] / m[2][2]
    return a - b * tm + d * tm * tm, b - 2 * d * tm, d


def pattern_peaks(dark: np.ndarray, line: LaneLine, rows: tuple[float, float]) -> list[Peak]:
    """The peaks of a lane down to what barely stands clear of its grain, for laying a ladder's pattern over them."""
    grain = detect.lane_grain(dark, line.x, line.width, line.lean)
    peaks = [b for b in detect.bands(dark, line.x, line.width, 0.002, line.lean)
             if rows[0] <= b.y <= rows[1] and b.fwhm >= 3 and b.prominence >= 4 * grain]
    if len(peaks) < 5:
        return []
    usual = sorted((b.prominence for b in peaks), reverse=True)[3]   # the fourth strongest: the strongest may be a blot of ink
    return [Peak(b.y, b.prominence / usual) for b in peaks]


def followed(line: LaneLine, dark: np.ndarray, rows: tuple[float, float]) -> LaneLine:
    """line moved and leaned to run down the middle of what shows in it, by up to 0.4 of its width at either end of rows. A
    ladder often runs at a slight angle to dividers drawn straight down, and leaves the columns looked at before its last
    bands."""
    h, w = dark.shape
    y0, y1 = max(0, int(max(rows[0], 0))), min(h, int(min(rows[1], h)) + 1)
    parts, half = 12, 4
    if y1 - y0 < 10 * parts or line.width < 10:
        return line
    quarter, each = max(1, int(line.width * 0.25)), (y1 - y0) // parts
    # how much the picture changes down each twelfth of the rows, at places across the lane
    ys = y0 + (np.arange(parts)[:, None] * each + np.arange(0, each, 2)[None, :])
    change = np.zeros((parts, 2 * half + 1))
    for o in range(-half, half + 1):
        mid = (line.x + line.lean * ys + o * 0.1 * line.width).astype(np.int64)
        a, b = np.maximum(0, mid - quarter), np.minimum(w, mid + quarter + 1)
        mean = detect.span_means(dark, ys.ravel(), a.ravel(), b.ravel()).reshape(ys.shape)
        change[:, o + half] = np.where((b - a <= quarter).any(axis=1), 0, mean.max(axis=1) - mean.min(axis=1))
    typical = max(float(np.median(change)), 1e-3)
    gain = np.log(change / typical + 0.05).tolist()
    best, top = (0, 0), -math.inf
    for a in range(-half, half + 1):
        for b in range(-half, half + 1):
            total = -0.02 * (abs(a) + abs(b))   # where nothing tells them apart, the line as it is
            for s in range(parts):
                total += gain[s][int(sround(a + (b - a) * (s + 0.5) / parts)) + half]
            if total > top:
                top, best = total, (a, b)
    step = 0.1 * line.width
    lean = (best[1] - best[0]) * step / (y1 - y0)
    return LaneLine(line.x + best[0] * step - lean * y0, line.lean + lean, line.width)


def pattern_bands(pattern: LadderPattern, dark: np.ndarray, line: LaneLine, rows: tuple[float, float],
                  first: int = 0) -> Optional[tuple[dict, list]]:
    """The ladder's bands in a lane, as (rows, missing): the row of each by its index in the ladder's size list, where the
    pattern clearly fits. A band too weak to stand out by itself is looked for once more where the pattern says it is.
    missing: the ones that should be inside rows and don't show at all. None when the pattern doesn't clearly fit."""
    dark = np.asarray(dark, dtype=np.float32)
    line = followed(line, dark, rows)
    fit = pattern.fit(pattern_peaks(dark, line, rows), rows, first)
    if fit is None:
        return None
    out = dict(fit.rows)
    if not fit.due:
        return out, []
    prof = detect._smooth(detect.lane_profile(dark, line.x, line.width, line.lean), 2)
    grain = detect.lane_grain(dark, line.x, line.width, line.lean)
    reach, side = 8, 9
    for k, y in fit.due.items():
        # the row that stands highest over the straight line between the rows either side of it
        at, rise = 0.0, 0.0
        for r in range(max(side, int(y) - reach), min(len(prof) - side, int(y) + reach + 1)):
            v = float(prof[r] - (prof[r - side] + prof[r + side]) / np.float32(2))
            if v > rise:
                at, rise = float(r), v
        if rise > 1.5 * grain and abs(at - y) < reach and rows[0] <= at <= rows[1]:
            out[k] = at
    return out, sorted(k for k in fit.due if k not in out)
