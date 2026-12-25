"""Edits to a project, the same as the Mac app makes them."""
from __future__ import annotations

import math
import re
from dataclasses import dataclass, field
from typing import Callable, NamedTuple, Optional

import numpy as np
from scipy.signal import find_peaks

from . import detect
from . import ladder_pattern
from . import labels as ql
from .detect import LaneLine
from .ladders import LadderPreset, LadderSystem
from .model import (BandAnnotation, BandBox, GelProject, LabelGroup, LabelRow, Ladder, LadderBand, LaneDivider, LaneGeometry, Line,
                    PixelRect, _is_sane_box, flip_mirrors, flip_word, sround)

# ---------------------------------------------------------------------------------------------------- lanes


def add_divider(p: GelProject, x: float, y: float, w: int, h: int, gel: Optional[int] = None) -> Optional[LaneDivider]:
    """A vertical divider through the clicked point (one click per gap between lanes). gel: side by side, a gel's number
    adds it to that gel's own lanes (dividers are in that gel's pixels)."""
    if gel is not None and not (1 <= gel <= len(p.strips)):
        return None
    d = LaneDivider.vertical(x, y)
    l = p.lanes_of(gel)
    l.dividers.append(d)
    l.dividers.sort(key=lambda d: d.x_top + d.x_bottom)
    p.set_lanes_of(l, gel)
    p.sync_lane_centers(w, h, gel)
    return d


def set_dividers(p: GelProject, xs: list[float], w: int, h: int, gel: Optional[int] = None) -> None:
    """Replaces all dividers with vertical ones at xs, the dot a little inside the visible gel. With none, the lanes go too,
    so no lane centres are left behind without dividers. gel: a gel's number works on that gel's own lanes (side by side)."""
    if gel is not None and not (1 <= gel <= len(p.strips)):
        return
    if gel is not None:
        top, a = p.strips[gel - 1].used_rows(h)
        height = a - top
    else:
        c = p.effective_crop(w, h)
        top, height = c.y0, c.height
    y = sround(top + height * 0.14)
    l = p.lanes_of(gel)
    l.dividers = [LaneDivider.vertical(x, y) for x in sorted(xs)]
    if not l.dividers:
        l.centers = []
    p.set_lanes_of(l, gel)
    p.sync_lane_centers(w, h, gel)


def bands_look_dark(working) -> bool:
    """Whether a picture's bands look dark on a light background: most of a gel is background, so its median sits near the
    background's end of the range the picture spans (0.1th to 99.9th percentile)."""
    from .image import percentile_65536, quantized
    g = quantized(working.analysis)
    lo, mid, hi = (percentile_65536(g, q) for q in (0.1, 50, 99.9))
    return mid - lo > hi - mid


def find_lanes(p: GelProject, working: Callable[[Optional[int]], object], count: Optional[int] = None,
               gel: Optional[int] = None) -> detect.LaneFit:
    """Find Lanes: evenly spaced lanes fitted to gel (None = the gel with the lanes; side by side a gel's own lanes), looked for
    the way the picture looks (dark on light or light on dark), in the columns its crop keeps. Top to bottom, the gels that sit
    pixel for pixel on the lanes gel (the other channel of the scan, an overlay of it) are looked at together with it.
    working(gel): a gel's working image, None for one that can't be read. Changes nothing; see place_dividers."""
    w = working(gel)
    if w is None:
        return detect.LaneFit()
    # only the columns the figure keeps of this gel: a lane cropped away isn't one of the figure's, and mustn't use up the count
    if gel is not None and 1 <= gel <= len(p.strips):
        left, right = p.strips[gel - 1].side_columns(w.width)
    else:
        c = p.effective_crop(w.width, w.height)
        left, right = c.x0, c.x1
    maps = [w.darkness(bands_look_dark(w))]
    if gel is None and not p.is_side_by_side:
        for k in range(1, len(p.strips) + 1):
            shift, scale = p.lane_alignment(k)
            if not (abs(shift) < 0.5 and abs(scale - 1) < 1e-6):
                continue
            s = working(k)
            if s is not None and (s.width, s.height) == (w.width, w.height):
                maps.append(s.darkness(bands_look_dark(s)))
    # every row, though: lanes run on above and below a narrow crop, and the bands there show where
    return detect.lanes_in_all(maps, count, (int(left), int(right)))


def place_dividers(p: GelProject, fit: detect.LaneFit, w: int, h: int, gel: Optional[int] = None) -> None:
    """Dividers between the lanes of fit (midway between each two), the edges counting as lanes, for gel (None: the lanes gel;
    side by side a gel's own lanes). Nothing changes for fewer than two lanes."""
    if len(fit.centers) < 2:
        return
    l = p.lanes_of(gel)
    l.outer_lanes = True
    p.set_lanes_of(l, gel)
    set_dividers(p, [(a + b) / 2 for a, b in zip(fit.centers, fit.centers[1:])], w, h, gel)


def auto_dividers(p: GelProject, working, count: Optional[int], gel: Optional[int] = None,
                  others: Optional[Callable[[int], object]] = None) -> detect.LaneFit:
    """find_lanes and place_dividers in one. working: the working image of gel. others(k): the working image of another gel (None
    when it can't be read), so the channels of one scan are looked at together. Returns the fit; with fewer than two lanes
    found nothing changes."""
    fit = find_lanes(p, lambda k: working if k == gel else others(k) if others is not None else None, count, gel)
    place_dividers(p, fit, working.width, working.height, gel)
    return fit


def geometry(p: GelProject, w: int, h: int, gel: Optional[int] = None) -> Optional[LaneGeometry]:
    """Lane geometry, from dividers or (for dividerless configs) from centers. gel: a gel's number gives that gel's own
    lanes (side by side), w x h being that gel's."""
    lanes = p.lanes_of(gel)
    g = LaneGeometry.resolve(lanes, float(w), float(h))
    if g is not None:
        return g
    c = lanes.centers
    if not c:
        return None
    half = lanes.width / 0.85 / 2
    lines = [Line(c[0] - half, c[0] - half)]
    for a, b in zip(c, c[1:]):
        m = (a + b) / 2
        lines.append(Line(m, m))
    lines.append(Line(c[-1] + half, c[-1] + half))
    return LaneGeometry(lines, float(h))


# ---------------------------------------------------------------------------------------------------- rotation


def _turned_row(y: float, lane: int, centers: list, shape: Optional[LaneGeometry], a0: float, a1: float, w: int, h: int) -> float:
    """The row a mark at row y of a lane is on when the picture (w x h) goes from angle a0 to a1, in degrees. Many small steps end where
    one big one does, and back again: with dividers (shape) the mark is on its lane at its own row, and the lane leans with the
    picture. Lanes that run straight down whatever the angle (centers) say only where the mark was with the picture unrotated, so it
    goes there and to the new angle from there."""
    cx, cy, d = (w - 1) / 2, (h - 1) / 2, math.radians(a1 - a0)
    if shape is not None and 1 <= lane <= shape.count:
        v = -math.sin(d) * (shape.center(lane, y) - cx) + math.cos(d) * (y - cy) + cy
    else:
        x = centers[lane - 1] - cx if 1 <= lane <= len(centers) else 0.0
        r0, r1 = math.radians(a0), math.radians(a1)
        if math.cos(r0) > 0.5 and math.cos(r1) > 0.5:
            v = -math.sin(r1) * x + math.cos(r1) * (y - cy + math.sin(r0) * x) / math.cos(r0) + cy
        else:   # near a quarter turn there is no such row
            v = -math.sin(d) * x + math.cos(d) * (y - cy) + cy
    return sround(v * 1e6) / 1e6   # without the last digits that are only arithmetic (29.999999999999996)


def _turn_dividers(l: Lanes, delta: float, w: int, h: int) -> None:
    """Turns the dividers of one gel's own lanes with its image (w x h), about its centre."""
    t = math.radians(delta)
    c, s = math.cos(t), math.sin(t)
    cx, cy, H = (w - 1) / 2, (h - 1) / 2, float(h)

    def turn(x, y):
        return c * (x - cx) + s * (y - cy) + cx, -s * (x - cx) + c * (y - cy) + cy

    for d in l.dividers:
        a, b, dot = turn(d.x_top, 0), turn(d.x_bottom, H), turn(d.x_at(d.dot_y, H), d.dot_y)
        # the turned line through a and b, by its x at the image's top and bottom rows
        m = 0 if abs(b[1] - a[1]) < 1e-9 else (b[0] - a[0]) / (b[1] - a[1])
        d.x_top = a[0] - m * a[1]
        d.x_bottom = a[0] + m * (H - a[1])
        d.dot_y = dot[1]


def _turn_marks(p: GelProject, strip: Optional[int], centers: list, turn_y) -> None:
    """The ticks, unit label and names of one gel, each at turn_y(its lane, its row)."""
    l = p.ladder
    if l is not None:
        n = l.lane
        if p.is_side_by_side:
            slot = p.lane_slot(l.lane)
            n = slot[1] if slot else 1
        for band in l.bands:
            if band.strip == strip:   # the other gels' marks are in their own pixels
                band.y = turn_y(n, band.y)
        if l.unit_y is not None and l.unit_strip == strip:
            l.unit_y = turn_y(n, l.unit_y)
    for a in p.annotations:
        if a.strip == strip:
            n = len(centers) if a.side == "right" else 1
            a.y = turn_y(n, a.y)
            if a.y2 is not None:
                a.y2 = turn_y(n, a.y2)


def rotate_marks(p: GelProject, delta: float, w: int, h: int) -> None:
    """Moves dividers, ticks and names with the image when it turns by delta degrees (counter-clockwise on screen, about the image
    centre), so they stay on their bands. Whole pixels would add up over the many small steps of a slider, so fractions are kept."""
    if not math.isfinite(delta) or abs(delta) <= 1e-9:
        return
    centers, now = list(p.lanes.centers), p.effective_rotation
    shape = LaneGeometry.resolve(p.lanes, float(w), float(h))
    _turn_marks(p, None, centers, lambda n, y: _turned_row(y, n, centers, shape, now - delta, now, w, h))
    _turn_dividers(p.lanes, delta, w, h)
    boxes_rotate(p, None, delta, w, h)
    p.sync_lane_centers(w, h)


def set_rotation(p: GelProject, degrees: float, w: int, h: int) -> None:
    if not math.isfinite(degrees):
        return
    before = p.effective_rotation
    p.rotate_deg = sround(degrees * 100) / 100
    rotate_marks(p, p.effective_rotation - before, w, h)


def set_strict(p: GelProject, strict: bool, w: int, h: int, strip_sizes: list[Optional[tuple[int, int]]] = (),
               strip: Optional[int] = None) -> bool:
    """Keep original pixels on or off for one gel: strip None = the gel with the lanes (the project's own setting, which
    the gels with no setting of their own follow), else gel k's own setting. Keeping them ignores the rotation (off
    applies it again); the marks of every gel whose rotation that changes follow, given the gels' working-image sizes (in
    strips order; None for a gel whose image can't be read). False, with nothing changed, when it can't be turned on because
    the gel is linked with gels that are rotated (links.strict_problem says why)."""
    from . import links   # (it uses this module)
    if strict and links.strict_problem(p, strip) is not None:
        return False
    before = p.effective_rotation
    strip_before = [0.0 if p.is_strict(k + 1) else s.rotate_deg for k, s in enumerate(p.strips)]
    if strip is None:
        p.strict = strict
    elif 1 <= strip <= len(p.strips):
        p.strips[strip - 1].strict = strict
    rotate_marks(p, p.effective_rotation - before, w, h)
    for i, size in enumerate(strip_sizes):
        if size is not None and i < len(p.strips):
            now = 0.0 if p.is_strict(i + 1) else p.strips[i].rotate_deg
            rotate_strip_marks(p, i + 1, now - strip_before[i], size[0], size[1])
    return True


# ---------------------------------------------------------------------------------------------------- stacked gels


def lane_x(p: GelProject, lane: int, strip: int) -> Optional[float]:
    """Lane n's centre in gel k's own pixels (the lanes are the main image's, lined up through the alignment)."""
    if p.is_side_by_side:   # each gel's own lanes
        r = p.ladder_lane_x(strip, lane) if 1 <= strip <= len(p.strips) else None
        return r[0] if r is not None else None
    if not (1 <= lane <= len(p.lanes.centers) and 1 <= strip <= len(p.strips)):
        return None
    shift, scale = p.lane_alignment(strip)   # the lanes are the lanes gel's, wherever it sits
    return scale * p.lanes.centers[lane - 1] + shift


def rotate_strip_marks(p: GelProject, strip: int, delta: float, w: int, h: int, on_lanes: bool = False) -> None:
    """Moves gel k's ticks, names and own dividers with its image when it turns by delta degrees (as rotate_marks). on_lanes: its
    picture stands as the gel with the lanes' does, so its lanes lean as that gel's dividers do."""
    if not math.isfinite(delta) or abs(delta) <= 1e-9 or not 1 <= strip <= len(p.strips):
        return
    # stacked, the lanes gel's lanes run straight down a strip; side by side a strip has its own, which lean like its dividers
    side, s = p.is_side_by_side, p.strips[strip - 1]
    own = p.lanes_of(strip) if side else p.lanes
    shape = LaneGeometry.resolve(own, float(w), float(h)) if side or on_lanes else None
    centers = list(own.centers) if side else [lane_x(p, n, strip) for n in range(1, len(own.centers) + 1)]
    now = 0.0 if p.is_strict(strip) else s.rotate_deg
    _turn_marks(p, strip, centers, lambda n, y: _turned_row(y, n, centers, shape, now - delta, now, w, h))
    if s.lanes is not None and s.lanes.dividers:
        _turn_dividers(s.lanes, delta, w, h)
        p.sync_lane_centers(w, h, strip)
    boxes_rotate(p, strip, delta, w, h)


def set_strip_rotation(p: GelProject, strip: int, degrees: float, w: int, h: int) -> None:
    """Straightens gel k (it resamples, so it only applies while that gel doesn't keep its original pixels); its marks
    move with it."""
    from . import links   # (it uses this module)
    if not 1 <= strip <= len(p.strips) or not math.isfinite(degrees):
        return
    s, keeps = p.strips[strip - 1], p.is_strict(strip)
    before = 0.0 if keeps else s.rotate_deg
    # linked with the gel with the lanes and standing as it does: one picture, so the lanes lean on it as on that gel
    group = None if p.is_side_by_side else links.group_of(p, strip)
    on_lanes = group is not None and 0 in group.members and (p.effective_rotation, p.turn, p.flip) == (before, s.turn, s.flip)
    s.rotate_deg = sround(degrees * 100) / 100
    rotate_strip_marks(p, strip, (0.0 if keeps else s.rotate_deg) - before, w, h, on_lanes)


def align_vertically(p: GelProject, gel: int, main_rows: tuple[float, float], gel_height: int) -> Optional[str]:
    """Auto-align gel k vertically against the gel with the lanes (side by side), sizing it too (see strips.vertical_fit).
    main_rows: the lanes gel's kept rows; gel_height: the gel's working height. Returns the note to show."""
    from .strips import vertical_fit
    if not 1 <= gel <= len(p.strips):
        return None
    s = p.strips[gel - 1]
    v = vertical_fit(p, gel, main_rows, s.used_rows(gel_height), p.is_strict(gel))
    s.shift, s.scale = v.shift, v.scale
    return v.note


def set_arrangement(p: GelProject, arrangement: str) -> None:
    """Stacks the gels top to bottom ("top_to_bottom") or puts them side by side ("side_by_side"). Every gel keeps its lanes,
    ticks, names and crop (a gel's own lanes stay in the file while stacked, unused). A gel's shift and stretch mean a sideways
    place when stacked and a vertical one side by side, so they start over (0 and 1) when the arrangement changes: line the
    gels up again after switching."""
    if p.arrangement == arrangement:
        return
    p.arrangement = arrangement
    for s in p.strips:
        s.shift, s.scale = 0.0, 1.0


def _mirror_centers(l: Lanes, w: int) -> None:
    """Lane centres mirrored left-right in a gel w wide, lane 1 still the leftmost. Only for lanes without dividers: with them the
    centres are worked out again from those."""
    if not l.dividers:
        l.centers = [w - 1 - c for c in reversed(l.centers)]


def turn(p: GelProject, strip: Optional[int], quarter_turns: int, w: int, h: int) -> None:
    """Turns a gel by quarter turns (strip None = the main image); w×h is its working image before. A half turn
    carries its marks across; a quarter turn makes lanes run the other way, so that gel's marks go (crop, and for the
    main image its dividers)."""
    q = quarter_turns % 4
    if q == 0:
        return

    def rotated(f: str) -> str:   # the flip comes after the turn: a quarter turn makes a mirror run the other way in the file's terms
        lr, tb = flip_mirrors(f)
        return flip_word(tb, lr) if q % 2 == 1 else f

    if strip is not None:
        if not 1 <= strip <= len(p.strips):
            return
        s = p.strips[strip - 1]
        s.flip = rotated(s.flip)
        s.turn = (s.turn + q) % 4
        if s.lanes is not None:   # this gel's own lanes (side by side) turn with it, or go when lanes would run the other way
            if q == 2:
                _mirror_centers(s.lanes, w)
                for d in s.lanes.dividers:
                    d.x_top, d.x_bottom, d.dot_y = w - 1 - d.x_bottom, w - 1 - d.x_top, h - 1 - d.dot_y
                s.lanes.dividers.sort(key=lambda d: d.x_top + d.x_bottom)
            else:
                s.lanes.dividers = []
                s.lanes.centers = []
        if q == 2:
            s.top, s.bottom = (None if s.bottom is None else h - s.bottom), (None if s.top is None else h - s.top)
            s.left, s.right = (None if s.right is None else w - s.right), (None if s.left is None else w - s.left)
            # a crop that doesn't fit the gel (it should have, before) goes back to the whole gel
            t, b = (0.0 if s.top is None else s.top), (float(h) if s.bottom is None else s.bottom)
            if not (t >= 0 and t < b <= h):
                s.top = s.bottom = None
            l, r = (0.0 if s.left is None else s.left), (float(w) if s.right is None else s.right)
            if not (l >= 0 and l < r <= w):
                s.left = s.right = None
        else:
            s.top = s.bottom = s.left = s.right = None   # a quarter turn swaps width and height: the crop starts over
    else:
        p.flip = rotated(p.flip)
        p.turn = (p.turn + q) % 4
        if q != 2:
            p.main_shift = 0.0   # a quarter turn swaps the gel's width and height: where it sat sideways starts over
        if q == 2:
            if p.crop is not None:
                r = p.crop
                p.crop = PixelRect(w - r.x1, h - r.y1, w - r.x0, h - r.y0)
            _mirror_centers(p.lanes, w)
            for d in p.lanes.dividers:
                d.x_top, d.x_bottom, d.dot_y = w - 1 - d.x_bottom, w - 1 - d.x_top, h - 1 - d.dot_y
            p.lanes.dividers.sort(key=lambda d: d.x_top + d.x_bottom)
        else:
            p.crop = None
            p.lanes.dividers = []
            p.lanes.centers = []
    l = p.ladder
    if l is not None:
        if q == 2:
            for b in l.bands:
                if b.strip == strip:
                    b.y = h - 1 - b.y
        else:
            l.bands = [b for b in l.bands if b.strip != strip]
        if l.unit_y is not None and l.unit_strip == strip:   # the unit label goes with its gel
            if q == 2:
                l.unit_y = h - 1 - l.unit_y
            else:
                l.unit_y = l.unit_strip = None
    if q == 2:
        for a in p.annotations:
            if a.strip == strip:
                a.y = h - 1 - a.y
                if a.y2 is not None:
                    a.y2 = h - 1 - a.y2
    else:
        remove_annotations(p, lambda a: a.strip == strip)
    if q == 2:
        boxes_half_turn(p, strip, w, h)
    else:
        p.measure.boxes = [b for b in p.measure.boxes if b.strip != strip]
    if strip is None and q == 2:
        p.sync_lane_centers(w, h)
    if strip is not None and q == 2 and 1 <= strip <= len(p.strips) and p.strips[strip - 1].lanes is not None:
        p.sync_lane_centers(w, h, strip)


def flip(p: GelProject, strip: Optional[int], left_right: bool, w: int, h: int) -> None:
    """Mirrors a gel (strip None = the main image) left-right or top-bottom as shown, after its quarter turns; w×h is its
    working image. The flip comes before the rotation, so the straightening angle changes sign (a mirrored picture leans
    the other way); the crop, rows and columns are mirrored about the centre to keep the same region framed, so the shown
    gel is exactly the old one mirrored in place. Its marks go with the image as in a half turn: a mirror left-right moves
    dividers, the crop and a strip's columns; one top-bottom moves ticks, names, the dividers' slant, the crop and a
    strip's rows. Lane labels keep their order."""
    if strip is not None:
        if not 1 <= strip <= len(p.strips):
            return
        s = p.strips[strip - 1]
        cur = s.flip
    else:
        cur = p.flip
    lr, tb = flip_mirrors(cur)
    nxt = flip_word(lr != left_right, tb != (not left_right))

    def negated(deg: float) -> float:
        return 0.0 if deg == 0 else -deg   # (no -0 in the file)

    def mirrored(lanes) -> None:
        if left_right:
            _mirror_centers(lanes, w)
        for d in lanes.dividers:
            if left_right:
                d.x_top, d.x_bottom = w - 1 - d.x_top, w - 1 - d.x_bottom
            else:
                d.x_top, d.x_bottom, d.dot_y = d.x_bottom, d.x_top, h - 1 - d.dot_y
        lanes.dividers.sort(key=lambda d: d.x_top + d.x_bottom)

    if strip is not None:
        s.flip = nxt
        s.rotate_deg = negated(s.rotate_deg)
        if s.lanes is not None:
            mirrored(s.lanes)
        if left_right:
            s.left, s.right = (None if s.right is None else w - s.right), (None if s.left is None else w - s.left)
            l, r = (0.0 if s.left is None else s.left), (float(w) if s.right is None else s.right)
            if not (l >= 0 and l < r <= w):
                s.left = s.right = None
        else:
            s.top, s.bottom = (None if s.bottom is None else h - s.bottom), (None if s.top is None else h - s.top)
            t, b = (0.0 if s.top is None else s.top), (float(h) if s.bottom is None else s.bottom)
            if not (t >= 0 and t < b <= h):
                s.top = s.bottom = None
    else:
        p.flip = nxt
        p.rotate_deg = negated(p.rotate_deg)
        if p.crop is not None:
            r = p.crop
            p.crop = (PixelRect(w - r.x1, r.y0, w - r.x0, r.y1) if left_right else PixelRect(r.x0, h - r.y1, r.x1, h - r.y0))
        mirrored(p.lanes)
    if not left_right:
        l = p.ladder
        if l is not None:
            for b in l.bands:
                if b.strip == strip:
                    b.y = h - 1 - b.y
            if l.unit_y is not None and l.unit_strip == strip:
                l.unit_y = h - 1 - l.unit_y
        for a in p.annotations:
            if a.strip == strip:
                a.y = h - 1 - a.y
                if a.y2 is not None:
                    a.y2 = h - 1 - a.y2
    boxes_mirror(p, strip, left_right, w, h)
    if strip is None:
        p.sync_lane_centers(w, h)
    elif p.strips[strip - 1].lanes is not None:
        p.sync_lane_centers(w, h, strip)


def remove_strip(p: GelProject, k: int) -> None:
    """Takes gel k (its number in strips) out, with its ticks and names; the gels under it move up one."""
    from . import links   # (it uses this module)
    if not 1 <= k <= len(p.strips):
        return
    before = p.copy()
    if k - 1 < p.main_slot:
        p.main_position = p.main_slot - 1
    del p.strips[k - 1]

    def renumber(s):
        return None if s is None else (s - 1 if s > k else s)

    if p.ladder is not None:
        p.ladder.bands = [b for b in p.ladder.bands if b.strip != k]
        for b in p.ladder.bands:
            b.strip = renumber(b.strip)
        if p.ladder.unit_strip == k:   # the unit label went with its gel
            p.ladder.unit_y = p.ladder.unit_strip = None
        else:
            p.ladder.unit_strip = renumber(p.ladder.unit_strip)
    remove_annotations(p, lambda a: a.strip == k)
    for a in p.annotations:
        a.strip = renumber(a.strip)
    p.measure.boxes = [b for b in p.measure.boxes if b.strip != k]
    for b in p.measure.boxes:
        b.strip = renumber(b.strip)
    links.drop_links_made_by_removing(p, before)


def reorder(p: GelProject, order: list[int]) -> None:
    """Puts the gels in a new order: order[i] is the current place (from 0 at the top) of the gel that goes to place
    i. Ignored unless it lists every place once."""
    ids = p.stack_order
    if len(order) != len(ids) or set(order) != set(range(len(ids))):
        return
    wanted = [ids[i] for i in order]
    old = p.strips
    number = {}   # old gel number → new
    strips = []
    for k in wanted:
        if k is not None:
            strips.append(old[k - 1])
            number[k] = len(strips)
    p.strips = strips
    p.main_position = wanted.index(None)
    if p.ladder is not None:
        p.ladder.bands = [b for b in p.ladder.bands if b.strip is None or b.strip in number]   # none should name a missing gel
        for b in p.ladder.bands:
            if b.strip is not None:
                b.strip = number[b.strip]
        if p.ladder.unit_strip is not None:
            p.ladder.unit_strip = number.get(p.ladder.unit_strip)
            if p.ladder.unit_strip is None:
                p.ladder.unit_y = None
    remove_annotations(p, lambda a: a.strip is not None and a.strip not in number)
    for a in p.annotations:
        if a.strip is not None:
            a.strip = number[a.strip]
    p.measure.boxes = [b for b in p.measure.boxes if b.strip is None or b.strip in number]
    for b in p.measure.boxes:
        if b.strip is not None:
            b.strip = number[b.strip]


def move_gel(p: GelProject, src: int, dst: int) -> None:
    """Moves the gel at place src in the stack (from 0 at the top) to place dst; the others keep their order. Each gel
    keeps its own settings, ticks and names."""
    order = list(range(len(p.stack_order)))
    if not (0 <= src < len(order) and 0 <= dst < len(order)) or src == dst:
        return
    order.insert(dst, order.pop(src))
    reorder(p, order)


def leveling_angle(a: tuple[float, float], b: tuple[float, float]) -> float:
    """The rotation change that levels a line from a to b: to horizontal if flatter than 45°, else vertical."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    if abs(dx) >= abs(dy):
        dxp, dyp = (-dx, -dy) if dx < 0 else (dx, dy)
        return math.degrees(math.atan2(dyp, dxp))
    dxp, dyp = (-dx, -dy) if dy < 0 else (dx, dy)
    return -math.degrees(math.atan2(dxp, dyp))


# ---------------------------------------------------------------------------------------------------- labels


def apply_quick_labels(p: GelProject, text: str, group_row_name: Optional[str] = None,
                       keep_titles: bool = True) -> ql.Result:
    """Lane labels from the shorthand. keep_titles: with no titles typed, keep the rows' current ones (pasting bare
    labels from another gel); off when the text is the project's own shorthand being edited."""
    typed, body = ql.split_row_name(text)
    names = ([r.name or "" for r in reversed([r for r in p.rows if r.type == "groups"])]
             if not typed and keep_titles else typed)
    if group_row_name is not None:
        names = names[:-1] + [group_row_name]
    items, warnings = ql.parse(body)
    r = ql.build(items, p.lane_count, p.ladder.lane if p.ladder else None, names)
    r.warnings = warnings + r.warnings
    layers = len(r.rows) - 1
    if len(typed) > layers:
        r.warnings.append(f"{len(typed)} row titles for {layers} label row{'' if layers == 1 else 's'} above the "
                          "lanes; the top ones were left out.")
    angle = p.label_angle   # the figure's one label angle survives retyping the labels
    group_angles = [row.rotation for row in p.rows if row.type == "groups"]   # and each group row's, by its place among them
    p.rows = r.rows
    if angle > 0:
        set_label_angle(p, angle)
    for row, was in zip([row for row in p.rows if row.type == "groups"], group_angles):
        row.rotation = was
    if r.ladder_lane is not None:
        if p.ladder is None:
            p.ladder = Ladder(lane=r.ladder_lane)
        else:
            p.ladder.lane = r.ladder_lane
    return r


def set_label_angle(p: GelProject, degrees: float) -> bool:
    """Stands the lane labels at degrees (0 horizontal, 90 straight up), any angle, brought into 0 to 360: set on every row
    of lane labels, so the figure has one angle (GelProject.label_angle). Returns False, changing nothing, when degrees isn't
    a number or there are no lane labels yet."""
    if not math.isfinite(degrees):
        return False
    angle = LabelRow.clamped_angle(degrees)
    rows = [r for r in p.rows if r.type == "lanes"]
    for r in rows:
        r.rotation = angle
    return bool(rows)


# ---------------------------------------------------------------------------------------------------- ladder


def add_tick(p: GelProject, y: float, size: Optional[float], auto: bool = False, lane: Optional[int] = None,
             gel_center_x: Optional[float] = None, strip: Optional[int] = None) -> LadderBand:
    """A tick at y (usually snapped to a band centre) on gel strip (None = the one with the lanes). The first tick
    also fixes the ladder lane and side."""
    if p.ladder is None:
        l = Ladder(lane=lane or 1)
        if lane is not None and gel_center_x is not None and lane <= len(p.lanes.centers):
            l.side = "right" if p.lanes.centers[lane - 1] > gel_center_x else "left"
        p.ladder = l
    elif lane is not None and not p.ladder.bands:
        p.ladder.lane = lane
    band = LadderBand(y, size, auto=auto and size is not None, strip=strip)
    p.ladder.bands.append(band)
    p.ladder.bands.sort(key=lambda b: p.stack_key(b.strip, b.y))
    return band


@dataclass
class FoundLadder:
    #: the lane searched (1-based, as the figure numbers them)
    lane: int
    #: bands found in the lane, inside the rows the gel shows in the figure
    found: int
    #: ticks added (a band that already had a tick gets no second one)
    added: int
    #: sizes were given top-down from the list, as guesses. False when the user had already confirmed a size: those
    #: are never re-assigned behind their back
    assigned: bool
    #: rows of faint bands that were ticked because the ladder's spacing says a band belongs there (a coloured
    #: reference band often scans much weaker than the rest)
    faint: list = field(default_factory=list)
    #: sizes left out of the top-down guess because the spacing says their band wasn't found at all
    skipped: list = field(default_factory=list)
    #: gel systems whose sizes for this ladder fit the bands clearly better than the list in use, by name. Only said, never
    #: applied: which gel and buffer were run is the user's to know
    fits: list = field(default_factory=list)

    def summary(self, sizes: int) -> str:
        """One line for the panel or the command line: what was found and what to check."""
        if self.found == 0:
            return f"No bands found in lane {self.lane}."
        s = f"Found {self.found} band{'' if self.found == 1 else 's'} in lane {self.lane}"
        s += "." if self.added == self.found else f", {self.added} new."
        if self.added > 0 and not self.assigned and sizes > 0:
            s += " Sizes weren't assigned, because some are already confirmed."
        if self.faint:
            n = len(self.faint)
            s += f" {'One is' if n == 1 else f'{n} are'} faint (row {_size_list(self.faint)}), ticked because the spacing fits a band there."
        if self.skipped:
            s += f" No band was found for {_size_list(self.skipped)}, so the sizes skip {'it' if len(self.skipped) == 1 else 'them'}."
        if self.fits:
            s += (f" The spacing fits the sizes for {' or '.join(self.fits)} better than the ones in use: "
                  "check which gel and buffer were run.")
        return s


def _size_list(v: list) -> str:
    from .model import format_size
    return " and ".join(format_size(x) for x in v)


def ladder_roughness(ys: list, sizes: list) -> float:
    """How unevenly log(size) falls down the lane when `sizes` go to the bands at `ys` in order: the mean squared relative
    change of slope from one gap to the next. A ladder's bands follow a smooth curve, so a size given to the wrong band
    shows as a kink. Infinite with fewer than four bands."""
    n = min(len(ys), len(sizes))
    if n < 4:
        return math.inf
    slopes = []
    for i in range(n - 1):
        if not (ys[i + 1] > ys[i] and sizes[i] > 0 and sizes[i + 1] > 0):
            return math.inf
        slopes.append((math.log10(sizes[i + 1]) - math.log10(sizes[i])) / (ys[i + 1] - ys[i]))
    total = 0.0
    for i in range(len(slopes) - 1):
        scale = abs(slopes[i + 1]) + abs(slopes[i])
        if scale <= 0:
            return math.inf
        total += ((slopes[i + 1] - slopes[i]) / scale) ** 2
    return total / (len(slopes) - 1)


def missing_band(strong: list, faint: list, sizes: list, others: Optional[list] = None) -> Optional[tuple[list, list]]:
    """When the ladder's sizes given top-down to the `strong` bands make a kinked curve, the change that straightens it: up to
    two of the `faint` bands to tick as well, or up to two sizes (by index) to leave out, as (add, drop). None when the plain
    top-down guess should stand.

    others: the same ladder's size lists for other gels and buffers, index for index the same proteins. Each possibility is
    judged by the list it fits best: with the wrong gel's sizes the right answer looks as kinked as a wrong one. A faint band
    that is really there beats a size with no band unless the spacing speaks clearly against it. Fewer than five bands say too
    little, and fewer than six too little to leave a size out."""
    if len(strong) < 5:
        return None
    lists = [sizes] + list(others or [])

    def rough(ys: list, drop: list) -> float:
        return min(ladder_roughness(ys, [s for i, s in enumerate(l) if i not in drop]) for l in lists)

    base = rough(sorted(strong), [])
    if not math.isfinite(base) or base <= 0:
        return None

    def subsets(v: list, up_to: int) -> list:
        out = [[]]
        if up_to < 1:
            return out
        for i in range(len(v)):
            out.append([v[i]])
            if up_to >= 2:
                out.extend([v[i], v[j]] for j in range(i + 1, len(v)))
        return out

    options = []
    for add in subsets(list(faint), min(2, len(sizes) - len(strong))):
        ys = sorted(list(strong) + add)
        for drop in subsets(list(range(len(sizes))), 2 if len(strong) >= 6 else 0):
            if not add and not drop:
                continue
            if len(ys) > len(sizes) - len(drop):
                continue
            # a size left off the end of the list changes nothing: the bands simply ran out
            if drop and drop[-1] >= len(ys) + len(drop) - 1:
                continue
            options.append((rough(ys, drop), add, drop))
    if not options:
        return None
    best = min(o[0] for o in options)
    a = min((o for o in options if not o[2]), key=lambda o: o[0], default=None)
    if a is not None and a[0] <= max(4 * best, 1e-9) and a[0] <= 0.75 * base:
        return sorted(a[1]), []
    if not best < 0.55 * base:
        return None
    close = [o for o in options if o[0] <= max(2 * best, 1e-9)]
    pick = min(close, key=lambda o: (len(o[2]), len(o[1]) + len(o[2]), o[0]))
    return sorted(pick[1]), pick[2]


def lane_columns(p: GelProject, strip: Optional[int], lane: int) -> Optional[tuple[float, float]]:
    """Lane `lane`'s centre column and width on gel `strip` (None = the gel with the lanes), in that gel's own pixels.
    None when the gel has no such lane."""
    if p.is_side_by_side:
        return p.ladder_lane_x(strip, lane)
    if not 1 <= lane <= len(p.lanes.centers):
        return None
    if strip is None:
        return p.lanes.centers[lane - 1], p.lanes.width
    if not 1 <= strip <= len(p.strips):
        return None
    x = lane_x(p, lane, strip)
    return None if x is None else (x, p.lanes.width * p.lane_alignment(strip)[1])


def _lane_shape(p: GelProject, strip: Optional[int], width: int, height: int) -> Optional[LaneGeometry]:
    """The shape of the lanes on gel strip's picture (width x height) when they are drawn as dividers, None when they aren't, or
    when nothing says how they lean there. Side by side every gel has dividers of its own. Stacked, a gel shares the lanes gel's
    through its alignment, which lines up the lanes' places at the top and says nothing of a lean, so they run straight down it,
    unless it is linked to that gel and stands as it does: then it is the same picture, and the lanes lean on it alike."""
    w, h = float(width), float(height)
    if strip is None or p.is_side_by_side:
        return LaneGeometry.resolve(p.lanes_of(strip), w, h)
    if not 1 <= strip <= len(p.strips):
        return None
    from . import links   # (it uses this module)
    s = p.strips[strip - 1]
    shift, scale = p.lane_alignment(strip)
    group = links.group_of(p, strip)
    if not (abs(shift) < 0.5 and abs(scale - 1) < 1e-6 and s.turn == p.turn and s.flip == p.flip
            and (0 if p.is_strict(strip) else s.rotate_deg) == p.effective_rotation
            and group is not None and 0 in group.members):   # (0: the gel with the lanes)
        return None
    return LaneGeometry.resolve(p.lanes, w, h)


def lane_line(p: GelProject, strip: Optional[int], lane: int, width: int, height: int) -> Optional[LaneLine]:
    """Lane `lane` of gel strip as lane_columns gives it, leaning as its dividers do. width x height: that gel's working image.
    None when the gel has no such lane."""
    col = lane_columns(p, strip, lane)
    if col is None:
        return None
    own = lane
    if p.is_side_by_side:
        slot = p.lane_slot(lane)
        own = slot[1] if slot else 1
    g = _lane_shape(p, strip, width, height) if height > 0 else None
    if g is None or not 1 <= own <= g.count:
        return LaneLine(col[0], 0.0, col[1])
    top = g.center(own, 0)
    lean = (g.center(own, float(height)) - top) / height
    # a lane that runs straight down keeps the place it always had, to the last digit
    return LaneLine(col[0], 0.0, col[1]) if abs(lean) < 1e-9 else LaneLine(top, lean, col[1])


def find_ladder_bands(p: GelProject, dark, strip: Optional[int], lane: int, sizes: list[float], rows: tuple[float, float],
                      gel_center_x: Optional[float], near: float = 6, systems: Optional[list] = None,
                      reassign: bool = False) -> Optional[FoundLadder]:
    """Ticks every band found in lane `lane` of gel `strip` (`dark` is that gel's signal map), then gives the ticks the
    ladder's `sizes` top-down as guesses. Bands outside `rows` (what the figure shows of the gel) are left alone, and so
    is a band within `near` px of a tick that gel already has. A ladder that has ticks keeps its own lane.

    Only this gel's ladder is sized (GelProject.ladder_groups): this gel, starting after the sizes the gels above it took when
    it carries their ladder on, and the gels under it that carry on from it. A confirmed size anywhere in it leaves all as they
    are. systems: the ladder's size lists for other gels and buffers (None: looked up in the library), used to tell which band
    is missing whatever list is in use. reassign: give the sizes again even when no tick is new.
    None when the gel has no such lane."""
    if p.ladder is not None and p.ladder.bands:
        lane = p.ladder.lane
    col = lane_line(p, strip, lane, dark.shape[1], dark.shape[0])
    if col is None or not (math.isfinite(col.x) and math.isfinite(col.width)) or col.width <= 0:
        return None
    known = _find_known_ladder(p, dark, strip, lane, col, sizes, rows, gel_center_x, systems)
    if known is not None:
        return known
    strong = [b for b in detect.bands(dark, col.x, col.width, lean=col.lean) if rows[0] <= b.y <= rows[1]]
    had = [b for b in (p.ladder.bands if p.ladder else []) if b.strip == strip]
    ladder = _ladder_ticks(p, strip)
    assignable = bool(sizes) and not any(not b.auto and b.size is not None for b in ladder)
    if systems is None:
        systems = _library_systems(p, sizes)

    def close(y: float, to: list) -> bool:
        return any(abs(b.y - y) <= near for b in to)

    # the ladder's bands on this gel: those found, and the ticks it has already, but not one marked as no ladder band
    ys = [b.y for b in strong if not close(b.y, [t for t in had if t.ignore])]
    all_ = sorted(ys + [b.y for b in ladder if b.strip == strip and not any(abs(y - b.y) <= near for y in ys)])
    # A band may be too faint to count, or not there at all, which would shift every size below it. The spacing shows where.
    faint, skipped, fits = [], [], []
    if assignable:
        start = _first_size(p, strip, sizes)
        weak = [y for y in _clear_faint_bands(dark, col, strong) if rows[0] <= y <= rows[1] and not close(y, had)]
        add, drop = _size_fix(all_, weak, sizes, start, systems)
        fits = _better_systems(sorted(all_ + add), sizes, start, drop, systems)
        # where the spacing says a band is missing, even a trace of one is that band
        traces = {k: y for k, y in _missing_traces(dark, col, sorted(all_ + add), sizes, start, drop, systems).items()
                  if rows[0] <= y <= rows[1] and not close(y, had)}
        faint = sorted(add + list(traces.values()))
        skipped = [sizes[k] for k in drop if k not in traces]
    added = 0
    for y in sorted([b.y for b in strong] + faint):
        if not close(y, had):
            add_tick(p, y, None, False, lane, gel_center_x, strip)
            added += 1
    assign = (added > 0 or reassign) and assignable
    if assign:
        reassign_ladder(p, sizes, strip, systems)
    return FoundLadder(lane, len(strong) + len(faint), added, assign, faint, skipped if assign else [], fits if assign else [])


def _find_known_ladder(p: GelProject, dark, strip: Optional[int], lane: int, line: LaneLine, sizes: list,
                       rows: tuple[float, float], gel_center_x: Optional[float], systems: Optional[list]) -> Optional[FoundLadder]:
    """find_ladder_bands for a ladder whose pattern is known (ladder_pattern): every size goes to the band standing where the
    pattern has it, whatever was missed above it. None, with nothing changed, for any other ladder, when some size is already
    confirmed, or when the pattern doesn't clearly fit this lane."""
    preset = _library_preset(p, sizes)
    pattern = ladder_pattern.of(preset.id) if preset is not None else None
    if pattern is None or any(not b.auto and b.size is not None for b in _ladder_ticks(p, strip)):
        return None
    first = _first_size(p, strip, sizes)
    if systems is None:
        systems = preset.systems
    fit = ladder_pattern.pattern_bands(pattern, dark, line, rows, first)
    if fit is None:
        return None
    found, missing = fit
    bands = sorted(((k, y) for k, y in found.items() if k < len(sizes)), key=lambda b: b[1])   # a gel may have run its last bands off
    # a tick already standing on a band stays where it is, unless it is marked as no ladder band
    had = [b for b in (p.ladder.bands if p.ladder else []) if b.strip == strip]
    ticks: list = []   # (tick, size)
    added = 0
    for i, (k, y) in enumerate(bands):
        gap = min(y - bands[i - 1][1] if i > 0 else math.inf, bands[i + 1][1] - y if i + 1 < len(bands) else math.inf)
        near = min((b for b in had if abs(b.y - y) <= min(10, gap / 3)), key=lambda b: abs(b.y - y), default=None)
        if near is None:
            ticks.append((add_tick(p, y, None, False, lane, gel_center_x, strip), sizes[k]))
            added += 1
        elif not near.ignore:
            ticks.append((near, sizes[k]))
    reassign_ladder(p, sizes, strip, systems, known=ticks)
    strong = detect.bands(dark, line.x, line.width, lean=line.lean)
    # (what is gone below the last band ran off the gel: nothing was skipped)
    end = min(len(sizes), bands[-1][0] if bands else 0)
    named = {k for k, _ in bands}
    return FoundLadder(lane, len(bands), added, True,
                       [y for _, y in bands if not any(abs(b.y - y) <= 8 for b in strong)],
                       [sizes[k] for k in missing if k < end],
                       _better_systems([y for _, y in bands], sizes, first,
                                       [k for k in range(first, len(sizes)) if k not in named], systems))


def reassign_ladder(p: GelProject, sizes: list, strip: Optional[int], systems: Optional[list] = None,
                    known: Optional[list] = None) -> None:
    """Gives gel strip and the gels under it that carry its ladder on their sizes again, as guesses: top-down from where the gels
    above leave off, leaving out a size whose band the spacing says isn't there. Other ladders keep theirs. known: gel strip's
    own sizes as (tick, size) where they are known already (any other tick on it has none)."""
    if p.ladder is None:
        return
    if systems is None:
        systems = _library_systems(p, sizes)
    group, top = p.ladder_group_of(strip), p.position_of(strip)
    for g in p.stack_order:
        if p.ladder_group_of(g) != group or p.position_of(g) < top:
            continue
        here = [b for b in p.ladder.bands if b.strip == g and p.is_in_figure(g, b.y)]
        if known is not None and g == strip:
            for b in here:
                b.size = next((size for tick, size in known if tick is b), None)
                b.auto = b.size is not None
            continue
        start = _first_size(p, g, sizes)
        _, drop = _size_fix(sorted(b.y for b in here if not b.ignore), [], sizes, start, systems)
        given = iter([s for i, s in enumerate(sizes) if i >= start and i not in drop])
        for b in sorted(here, key=lambda b: b.y):
            b.size = None if b.ignore else next(given, None)
            b.auto = b.size is not None


def settle_guesses(p: GelProject, tick, sizes: list, systems: Optional[list] = None) -> int:
    """After the user has said what size tick (one of p.ladder.bands) is: the sizes that are still guesses on its gel move so that
    they agree with it. Of the ways to give the list's sizes in order that keep every size the user set, this takes the one whose
    log(size) runs most evenly down the lane, a size skipped between two bands counting against it. A guess at the bottom for which
    no size is left loses its size. The gels under it that carry its ladder on are then guessed again, unless one of their sizes is
    the user's.

    Only guesses change, never a size the user set. Nothing changes when the tick's size isn't in sizes, or when the user's own sizes
    can't all be right in this order. Returns how many ticks changed."""
    sizes = list(sizes)
    if (p.ladder is None or not any(b is tick for b in p.ladder.bands) or tick.ignore or tick.size not in sizes
            or not p.is_in_figure(tick.strip, tick.y)):
        return 0
    strip, before = tick.strip, [(b, b.size, b.auto) for b in p.ladder.bands]
    if systems is None:
        systems = _library_systems(p, sizes)
    ticks = _ladder_ticks(p, strip)
    bands = sorted((b for b in ticks if b.strip == strip and b.size is not None), key=lambda b: b.y)

    def place(size: float) -> Optional[int]:
        return sizes.index(size) if size in sizes else None

    # where in the list each size of the user's own is; one that isn't in it says nothing about the others
    fixed = {i: place(b.size) for i, b in enumerate(bands) if not b.auto and b.size in sizes}
    under = [b for b in ticks if p.position_of(b.strip) > p.position_of(strip)]
    theirs = [b for b in under if not b.auto and b.size is not None]
    end = min((place(b.size) for b in theirs if b.size in sizes), default=len(sizes))
    given = sizes_agreeing([b.y for b in bands], fixed, _first_size(p, strip, sizes), end, _size_lists(sizes, systems))
    if given is None:
        return 0
    for i, b in enumerate(bands):
        if b.auto:
            b.size = sizes[given[i]] if i < len(given) else None
            b.auto = i < len(given)
    if under and not theirs:
        reassign_ladder(p, sizes, min((b.strip for b in under), key=p.position_of), systems)
    return sum(1 for b, size, auto in before if (b.size, b.auto) != (size, auto))


def sizes_agreeing(ys: list, fixed: dict, first: int, end: int, lists: list) -> Optional[list]:
    """Which size (by index) each band at ys gets, top to bottom, when the bands in fixed have the ones given there and all lie in
    first..<end. Fewer than ys when the sizes run out at the bottom. None when no order-keeping choice agrees with fixed."""
    last = max(fixed, default=None)
    if last is None or last >= len(ys) or first >= end:
        return None
    n = min(len(ys), last + 1 + max(0, end - 1 - fixed[last]))   # the bands under the last fixed one that still have a size to take
    skips = 1 if n > 16 else 3
    best: Optional[tuple] = None
    tried = 0
    given: list = []

    def place(i: int, left: int) -> None:
        nonlocal best, tried
        if tried >= 50_000:   # a very long list of one's own
            return
        if i == n:
            tried += 1
            # the bands may follow the sizes of another gel or buffer (lists), so each choice is judged by the list it fits best
            rough = min((ladder_roughness(ys[:n], [l[k] for k in given]) for l in lists), default=math.inf)
            cost = (n * math.log(rough + 0.01) if math.isfinite(rough) else 0.0) + 3 * (skips - left)
            if best is None or cost < best[0]:
                best = (cost, list(given))
            return
        low = first if i == 0 else given[-1] + 1
        high = min(end - (n - i), end if i == 0 else low + left)
        for k in range(low, high + 1) if i not in fixed else ((fixed[i],) if low <= fixed[i] <= high else ()):
            given.append(k)
            place(i + 1, left if i == 0 else left - (k - low))
            given.pop()

    place(0, skips)
    return best[1] if best is not None else None


def place_group(p: GelProject, text: str, first: int, last: int) -> tuple[int, int]:
    """Puts a group label over lanes first to last in the row where it belongs, and says where it went (row, group). Wider groups
    stand over narrower ones, so the row is above every group these lanes hold and below every group that holds them. Among the rows
    with room there, the one whose groups are about as wide is taken (an empty group row before any other); without one a new row is
    made. The figure's own sizes for single labels stay with their labels."""
    new = LabelGroup(text, list(range(first, last + 1)))

    def over(g) -> bool:
        return g.first <= last and g.last >= first

    def holds(g) -> bool:
        return g.first <= first and g.last >= last and g.last - g.first > last - first

    # the row it has to be above, and the row it has to be below
    under = max((i for i, r in enumerate(p.rows) if r.type == "lanes" or any(over(g) and not holds(g) for g in r.groups)), default=-1)
    above = next((i for i, r in enumerate(p.rows) if i > under and r.type == "groups" and any(holds(g) for g in r.groups)), len(p.rows))
    best = None
    for i in range(under + 1, above):
        r = p.rows[i]
        if r.type != "groups" or any(over(g) for g in r.groups):
            continue
        widths = sorted(g.last - g.first + 1 for g in r.groups)
        unlike = abs(math.log((last - first + 1) / widths[len(widths) // 2])) if widths else -1.0
        if best is None or unlike < best[1]:
            best = (i, unlike)
    if best is not None:
        p.rows[best[0]].groups.append(new)
        return best[0], len(p.rows[best[0]].groups) - 1
    p.rows.insert(above, LabelRow(type="groups", groups=[new]))
    sizes = {}
    for key, v in p.style.text_sizes.items():   # keyed by row: the rows above the new one moved up by one
        parts = key.split(".")
        if len(parts) >= 2 and parts[0] in ("lane", "group", "rowname") and parts[1].isdigit() and int(parts[1]) >= above:
            parts[1] = str(int(parts[1]) + 1)
        sizes[".".join(parts)] = v
    p.style.text_sizes = sizes
    return above, 0


def _ladder_ticks(p: GelProject, strip: Optional[int]) -> list:
    """The ticks that count in the ladder gel strip is part of: shown in the figure and not marked as no ladder band."""
    group = p.ladder_group_of(strip)
    return [b for b in (p.ladder.bands if p.ladder else [])
            if not b.ignore and p.is_in_figure(b.strip, b.y) and p.ladder_group_of(b.strip) == group]


def _first_size(p: GelProject, strip: Optional[int], sizes: list) -> int:
    """Where in sizes gel strip's first tick starts: after the last size given on the gels above it that share its ladder."""
    here = p.position_of(strip)
    above = [b for b in _ladder_ticks(p, strip) if p.position_of(b.strip) < here]
    return max(max((sizes.index(b.size) + 1 for b in above if b.size in sizes), default=0), len(above))


def _library_preset(p: GelProject, sizes: list) -> Optional[LadderPreset]:
    """The library's ladder that has the size list sizes: the one the project names, else the first one with it."""
    from . import ladders
    sizes = list(sizes)
    presets = [q for q in ladders.all_presets() if any(s.sizes == sizes for s in q.systems)]
    name = p.ladder.name if p.ladder else None
    return next((q for q in presets if q.display_name == name), presets[0] if presets else None)


def _library_systems(p: GelProject, sizes: list) -> list:
    """The ladder's size lists for other gels and buffers (see _library_preset). Empty when sizes isn't one of the preset's own
    lists (an edited list has no counterpart on another gel)."""
    preset = _library_preset(p, sizes)
    return preset.systems if preset is not None else []


def _size_lists(sizes: list, systems: list) -> list:
    """sizes first, then every other list of systems that goes at least as far down (index i is the same protein in each)."""
    out = [list(sizes)]
    for s in systems:
        l = list(s.sizes[:len(sizes)])
        if len(s.sizes) >= len(sizes) and l not in out:
            out.append(l)
    return out


def _size_fix(ys: list, faint: list, sizes: list, start: int, systems: list) -> tuple[list, list]:
    """missing_band for ticks at ys whose sizes start at index start of sizes; the sizes left out count from the start of sizes."""
    if start >= len(sizes) or len(ys) >= len(sizes) - start:
        return [], []
    lists = [l[start:] for l in _size_lists(sizes, systems)]
    fix = missing_band(ys, faint, lists[0], lists[1:])
    return ([], []) if fix is None else (fix[0], [k + start for k in fix[1]])


def _better_systems(ys: list, sizes: list, start: int, drop: list, systems: list) -> list:
    """The gel systems whose sizes run down the lane much more smoothly than the ones in use, by name; empty when the ones in use
    fit, or there are too few bands to tell. Lists that differ in one size only can't be told apart, so both are named."""
    if len(ys) < 7:
        return []

    def kept(l: list) -> list:
        return [s for i, s in enumerate(l) if i >= start and i not in drop]

    def alike(a: list, b: list) -> bool:
        return sum(1 for x, y in zip(kept(a), kept(b)) if abs(x / y - 1) > 0.03) < 2

    now = ladder_roughness(ys, kept(sizes))
    others = [(l, ladder_roughness(ys, kept(l))) for l in _size_lists(sizes, systems)[1:] if not alike(l, sizes)]
    best = min(others, key=lambda o: o[1], default=None)
    if best is None or not best[1] < 0.35 * now:
        return []
    return [next(s.name for s in systems if list(s.sizes[:len(sizes)]) == l) for l, _ in others if alike(l, best[0])]


def _missing_traces(dark, line: LaneLine, ys: list, sizes: list, start: int, drop: list, systems: list) -> dict:
    """For each size left out (drop, by index) whose neighbours have bands: the row of the clearest peak near where it should be,
    between them, however weak against the strong bands, if it stands clear of the lane's grain and of any other peak there."""
    if not drop:
        return {}
    given = [k for k in range(start, len(sizes)) if k not in drop]   # given[i] is the size of ys[i]
    peaks = detect.bands(dark, line.x, line.width, 0.003, line.lean)
    grain = detect.lane_grain(dark, line.x, line.width, line.lean)
    out = {}
    for d in drop:
        if d - 1 not in given:
            continue
        i = given.index(d - 1)
        if i + 1 >= len(ys) or i + 1 >= len(given) or given[i + 1] != d + 1:
            continue
        gap = ys[i + 1] - ys[i]
        # the share of the way down log(size) puts it at, by each of the ladder's lists, and a fifth of the gap either side
        shares = [math.log(l[d - 1] / l[d]) / math.log(l[d - 1] / l[d + 1]) for l in _size_lists(sizes, systems)]
        lo, hi = ys[i] + (min(shares) - 0.2) * gap, ys[i] + (max(shares) + 0.2) * gap
        there = sorted((b for b in peaks if lo <= b.y <= hi and b.prominence >= 4 * grain and 3 <= b.fwhm <= 0.5 * gap
                        and abs(b.y - ys[i]) > 8 and abs(b.y - ys[i + 1]) > 8), key=lambda b: -b.prominence)
        if there and (len(there) == 1 or there[1].prominence <= 0.5 * there[0].prominence):
            out[d] = there[0].y
    return out


def _clear_faint_bands(dark, line: LaneLine, strong: list) -> list:
    """Faint bands of a lane that detect.bands leaves out: peaks that stand clear of the lane's own unevenness, are about as wide
    as its strong bands and aren't on the shoulder of one. The four clearest at most, top to bottom."""
    if not strong:
        return []
    prof = detect.lane_profile(dark, line.x, line.width, line.lean)
    away = np.ones(len(prof), dtype=bool)
    at = np.arange(len(prof))
    for b in strong:
        away &= np.abs(at - b.y) > 1.5 * b.fwhm + 8
    rest = np.abs(prof - detect._smooth(prof, 8))[away].astype(np.float64)
    noise = float(np.median(rest)) / 0.6745 if len(rest) > 50 else 0.0
    usual = float(np.median([b.fwhm for b in strong]))
    clear = [b for b in detect.bands(dark, line.x, line.width, 0.015, line.lean)
             if b.prominence >= 5 * noise and 0.4 * usual <= b.fwhm <= 2.5 * usual
             and not any(abs(t.y - b.y) <= max(8, 0.75 * t.fwhm) for t in strong)]
    return sorted(b.y for b in sorted(clear, key=lambda b: -b.prominence)[:4])


def ladder_sizes(p: GelProject, preset: Optional[LadderPreset]) -> list[float]:
    if p.ladder is not None and p.ladder.sizes is not None:
        return p.ladder.sizes
    return preset.sizes if preset else []


def suggested_size(p: GelProject, y: float, preset: Optional[LadderPreset], strip: Optional[int] = None) -> Optional[float]:
    """The size whose rank matches the tick's rank from the top, through the gels that share its ladder (see
    GelProject.ladder_groups). Ticks a crop hides don't count. A guess."""
    sizes = ladder_sizes(p, preset)
    key = p.stack_key(strip, y - 0.5)
    group = p.ladder_group_of(strip)
    above = len([b for b in (p.ladder.bands if p.ladder else [])
                 if not b.ignore and p.is_in_figure(b.strip, b.y) and p.ladder_group_of(b.strip) == group
                 and p.stack_key(b.strip, b.y) < key])
    return sizes[above] if above < len(sizes) else None


def set_own_ladder(p: GelProject, strip: Optional[int], on: bool, preset: Optional[LadderPreset] = None) -> None:
    """Gives gel strip (None = the one with the lanes) its own ladder, or has it carry on from the gel above again. When that
    changes how the gels are grouped, that gel's sizes and those of the gels that carry its ladder on are assigned top-down
    again, as Assign top-down does (a guess, marked auto), if the project has a ladder with a size list. The other gels keep
    theirs, bands left out by Find Bands included. preset supplies the list when the ladder has none yet."""
    groups = p.ladder_groups
    if strip is None:
        p.own_ladder = on
    elif 1 <= strip <= len(p.strips):
        p.strips[strip - 1].own_ladder = on
    else:
        return
    if p.ladder_groups == groups:   # the top gel starts its group either way
        return
    sizes = ladder_sizes(p, preset)
    if p.ladder is not None and sizes:
        _assign_from(p, sizes, p.position_of(strip))


def _assign_from(p: GelProject, sizes: list, first: int) -> None:
    """GelProject.assign_ladder for the gel at place first (from 0 at the top) and the ones that carry its ladder on; 0 does every
    gel. Gels above it in its group keep their sizes, and it goes on after the last of those in the list, so a band left out of
    them stays left out."""
    if first <= 0:
        p.assign_ladder(sizes)
        return
    group = {g: p.ladder_group_of(g) for g in p.stack_order}
    ours = next(group[g] for g in p.stack_order if p.position_of(g) == first)
    p.ladder.bands.sort(key=lambda b: p.stack_key(b.strip, b.y))
    used = 0
    for b in p.ladder.bands:
        if group.get(b.strip) != ours or not p.is_in_figure(b.strip, b.y):
            continue
        if p.position_of(b.strip) < first:
            if not b.ignore:
                used = max(used + 1, sizes.index(b.size) + 1 if b.size in sizes else 0)
            continue
        if b.ignore:
            b.size, b.auto = None, False
            continue
        b.size = sizes[used] if used < len(sizes) else None
        b.auto = b.size is not None
        used += 1


def apply_preset(p: GelProject, preset: LadderPreset) -> None:
    """Adopts a preset's size list and guesses sizes for the ticks top-down (marked auto)."""
    if p.ladder is None:
        p.ladder = Ladder()
    another = p.ladder.name is not None and p.ladder.name != preset.display_name
    p.ladder.name = preset.display_name
    p.ladder.unit = preset.unit
    sys_ = preset.system(p.ladder.system) or (preset.systems[0] if preset.systems else None)
    sizes = sys_.sizes if sys_ else preset.sizes
    p.ladder.sizes = list(sizes)
    p.ladder.system = sys_.name if sys_ else None
    # a tick a crop hides is not assigned, and the other ladder's size on it would come back as a checked one with a wider crop
    for b in p.ladder.bands:
        if another and not p.is_in_figure(b.strip, b.y):
            b.size, b.auto = None, False
    p.assign_ladder(sizes)


def apply_system(p: GelProject, preset: LadderPreset, system: LadderSystem) -> None:
    """A gel system's apparent sizes. Ticks keep their protein: the i-th size of the old list becomes the i-th of
    the new one (None if that band runs off the new gel). Guess/confirmed flags stay."""
    if p.ladder is None:
        p.ladder = Ladder()
    old = p.ladder.sizes if p.ladder.sizes is not None else preset.sizes
    for b in p.ladder.bands:
        if b.size is None or b.size not in old:
            continue
        k = old.index(b.size)
        b.size = system.sizes[k] if k < len(system.sizes) else None
    p.ladder.name = preset.display_name
    p.ladder.unit = preset.unit
    p.ladder.sizes = list(system.sizes)
    p.ladder.system = system.name


def parse_sizes(text: str) -> list[float]:
    """"250, 130 | 100 70" → [250, 130, 100, 70]; largest first."""
    out = []
    for tok in re.split(r"[,;| \t\n]+", text):
        tok = tok.replace("kDa", "").replace("bp", "")
        try:
            v = float(tok)
        except ValueError:
            continue
        if v > 0:
            out.append(v)
    return sorted(out, reverse=True)


# ---------------------------------------------------------------------------------------------------- names


def add_annotation(p: GelProject, text: str, y: float, marker: str = "arrow", side: Optional[str] = None,
                   strip: Optional[int] = None) -> BandAnnotation:
    s = side or ("left" if p.ladder is not None and p.ladder.side == "right" else "right")
    a = BandAnnotation(y, text, marker=marker, side=s, strip=strip)
    p.annotations.append(a)
    return a


def _keep_annotations(p: GelProject, keep: list[int]) -> None:
    p.annotations = [p.annotations[i] for i in keep]
    p.style.remap_name_sizes(keep)   # every name keeps its own single-name size


def remove_annotations(p: GelProject, is_removed: Callable[[BandAnnotation], bool]) -> int:
    """Takes out the band names is_removed picks, so every other name keeps its own single-name size. Returns how many
    went."""
    keep = [i for i, a in enumerate(p.annotations) if not is_removed(a)]
    removed = len(p.annotations) - len(keep)
    if removed:
        _keep_annotations(p, keep)
    return removed


def delete_annotation(p: GelProject, index: int) -> None:
    """Takes out band name number index (from 0), as remove_annotations does."""
    if 0 <= index < len(p.annotations):
        _keep_annotations(p, [i for i in range(len(p.annotations)) if i != index])


# ---------------------------------------------------------------------------------------------------- rows


def rows_message(height: int) -> str:
    """What to tell the user when rows can't be used."""
    return f"Rows must be top,bottom with top < bottom, inside 0–{height}."


def set_strip_rows(p: GelProject, k: int, top: float, bottom: float, height: int) -> bool:
    """Sets the rows of gel k (its number in strips) that go into the figure. top and bottom are clamped to 0…height (the
    gel's height in its turned image). Returns False, with the rows left as they were, when that leaves no rows (top must
    be less than bottom) or either isn't a number."""
    if not (1 <= k <= len(p.strips) and math.isfinite(top) and math.isfinite(bottom) and height > 0):
        return False
    h = float(height)
    t, b = min(max(top, 0.0), h), min(max(bottom, 0.0), h)
    if not t < b:
        return False
    p.strips[k - 1].top, p.strips[k - 1].bottom = t, b
    return True


def crop_message(width: int, height: int) -> str:
    """The message for a crop that can't be used."""
    return f"A crop must be X0,Y0,X1,Y1 with X0 < X1 and Y0 < Y1, inside 0–{width} across and 0–{height} down."


def set_strip_crop(p: GelProject, k: int, left: float, top: float, right: float, bottom: float, width: int,
                   height: int) -> bool:
    """Sets the crop of gel k (its number in strips): the columns and rows of it that go into the figure, clamped to the gel's
    image (width × height, after its quarter turns). Returns False, with the crop left as it was, when that leaves nothing
    (left must be less than right, top less than bottom) or a value isn't a number."""
    if not (1 <= k <= len(p.strips) and all(math.isfinite(v) for v in (left, top, right, bottom)) and width > 0 and height > 0):
        return False
    w, h = float(width), float(height)
    l, r = min(max(left, 0.0), w), min(max(right, 0.0), w)
    t, b = min(max(top, 0.0), h), min(max(bottom, 0.0), h)
    if not (l < r and t < b):
        return False
    s = p.strips[k - 1]
    s.left, s.right, s.top, s.bottom = l, r, t, b
    return True


def align_strip(p: GelProject, k: int, shift: float, scale: float) -> None:
    """Stores the fit of gel k to the lanes (find_alignment's shift and scale): the fit is to the lanes wherever the gel with
    the lanes sits, and a gel's shift is its place in the figure (GelProject.shift_to_store)."""
    s = p.strips[k - 1]
    s.shift, s.scale = p.shift_to_store(shift, scale), scale


def place_gel(p: GelProject, k: Optional[int], v: float) -> None:
    """Puts gel k (None = the gel with the lanes) at shift v: whole pixels for the lanes gel and for a gel that keeps its
    original pixels, hundredths of a pixel for the others. No other gel's place changes."""
    if not math.isfinite(v):
        return
    limit = 1_000_000.0
    if k is not None:
        p.strips[k - 1].shift = min(max(sround(v) if p.is_strict(k) else sround(v * 100) / 100, -limit), limit)
    else:
        p.main_shift = min(max(sround(v), -limit), limit)


def set_row_angle(p: GelProject, row: int, degrees: float) -> bool:
    """Stands the group labels of row row (its place in rows, index 0 on the gel) at degrees, any angle, brought into
    0 ..< 360: each group row has its own, the underline stays flat. Returns False, changing nothing, when degrees isn't a
    number or row isn't a row of group labels (lane labels share the figure's one angle: set_label_angle)."""
    if not (math.isfinite(degrees) and 0 <= row < len(p.rows) and p.rows[row].type == "groups"):
        return False
    p.rows[row].rotation = LabelRow.clamped_angle(degrees)
    return True


def move_lane_label(p: GelProject, src: int, dst: int) -> bool:
    """Moves lane src's label to lane dst (both from 1) in the row of lane labels, the labels in between moving one lane
    along, as when reordering a list; a label's own text size goes with it. Lanes, dividers and group rows stay put.
    Returns False, changing nothing, when there's no such row or lane, or src == dst."""
    r = next((i for i, row in enumerate(p.rows) if row.type == "lanes"), None)
    if src == dst or r is None:
        return False
    labels = p.rows[r].labels
    n = max(p.lane_count, len(labels))
    if not (1 <= src <= n and 1 <= dst <= n):
        return False
    labels += [""] * (n - len(labels))
    order = list(range(1, n + 1))   # order[i] is the lane whose label ends up in lane i + 1
    order.insert(dst - 1, order.pop(src - 1))
    p.rows[r].labels = [labels[old - 1] for old in order]
    key = lambda lane: f"lane.{r}.{lane}"
    old_sizes = dict(p.style.text_sizes)
    for lane in range(1, n + 1):
        p.style.text_sizes.pop(key(lane), None)
    for i, old in enumerate(order):
        if key(old) in old_sizes:
            p.style.text_sizes[key(i + 1)] = old_sizes[key(old)]
    return True


# ---------------------------------------------------------------------------------------------------- crop


def suggest_crop(p: GelProject, w: int, h: int) -> PixelRect:
    """Lanes with a small margin across; top to bottom, stopping below the lowest labelled ladder band."""
    r = PixelRect(0, 0, w, h)
    g = geometry(p, w, h)
    if g is not None and g.count > 0:
        first, last = g.boundaries[0], g.boundaries[g.count]
        r.x0 = max(0.0, min(first.x_top, first.x_bottom) - 6)
        r.x1 = min(float(w), max(last.x_top, last.x_bottom) + 6)
    labelled = [b.y for b in (p.ladder.bands if p.ladder else []) if not b.ignore and b.size is not None and b.strip is None]
    if labelled:
        ys = sorted(b.y for b in p.ladder.bands if b.strip is None)
        gaps = sorted(b - a for a, b in zip(ys, ys[1:]))
        step = gaps[len(gaps) // 2] if gaps else 60
        r.y1 = min(float(h), max(labelled) + max(40, step * 0.6))
    return r.normalized(w, h)


# ---------------------------------------------------------------------------------------------------- measuring bands
#
# A band is measured inside a box the user can see and move: the sum over the box of how far each pixel is from the
# background (the median of a thin border around the box), in the image file's own values. Detection only proposes a box.


class Measured(NamedTuple):
    #: the part of the box that is inside the image
    rect: PixelRect
    #: pixels measured (padding left out)
    area: int
    #: mean stored value inside the box
    mean: float
    #: background per pixel as a stored value; None when none was taken off
    background: Optional[float]
    #: the sum over the box of how far each pixel is from the background toward the band (negative differences count)
    signal: float
    #: pixels at the end of the scale on the band's side: their true signal is unknown, so the sum is too small
    saturated: int


@dataclass
class BoxMeasurement:
    name: Optional[str]
    strip: Optional[int]
    #: lane, as the figure numbers them, when the box's centre is in one
    lane: Optional[int]
    rect: PixelRect
    area: int
    mean: float
    background: Optional[float]
    signal: float
    saturated: int
    #: the box's place in p.measure.boxes, which is how normalized and loading_row name it
    index: Optional[int] = None


def measure(rect: PixelRect, w, bands_dark: bool, settings) -> Measured:
    """Measures rect on w (a gel's WorkingImage). bands_dark: bands are darker than the background."""
    img = w.picture   # the scan as it is; only a rotation's corners are left out
    H, W = img.shape
    box = BandBox(rect).pixels
    x0, y0 = max(0, int(box.x0)), max(0, int(box.y0))
    x1, y1 = min(W, int(box.x1)), min(H, int(box.y1))
    inside = PixelRect(float(x0), float(y0), float(max(x0, x1)), float(max(y0, y1)))
    if not (x0 < x1 and y0 < y1):
        return Measured(inside, 0, 0.0, None, 0.0, 0)

    # Each pixel as the value the file stores, counted from black (0) to white (top). An image that isn't rotated holds
    # exactly the file's whole numbers, so they are recovered exactly and the sums are whole numbers too.
    scale = w.source.scale
    top = scale.max_value
    exact = top > 1 and abs(w.rotation) < 1e-9

    def levels(ys: slice, xs: slice) -> np.ndarray:
        v = img[ys, xs].astype(np.float64) * top
        return np.floor(v + 0.5) if exact else v

    bg = None
    if settings.background == "border":
        b = settings.border
        ys, xs = slice(max(0, y0 - b), min(H, y1 + b)), slice(max(0, x0 - b), min(W, x1 + b))
        keep = ~w.padding[ys, xs]
        keep[y0 - ys.start:y1 - ys.start, x0 - xs.start:x1 - xs.start] = False   # the box itself is not its own background
        ring = levels(ys, xs)[keep]
        if ring.size:
            bg = float(np.median(ring))   # the mean of the two middle values when there is an even number
    elif settings.background == "above_below":
        def strip(top: int, bottom: int) -> Optional[float]:
            """A strip's mean over the box's columns, each column by its median, so a speck of dust doesn't count."""
            if top >= bottom:
                return None
            rows, columns = slice(top, bottom), slice(x0, x1)
            v = np.where(w.padding[rows, columns], np.nan, levels(rows, columns))
            v = v[:, ~np.isnan(v).all(axis=0)]
            return float(np.cumsum(np.nanmedian(v, axis=0))[-1]) / v.shape[1] if v.shape[1] else None

        # a box at the gel's edge has one of them only
        sides = [s for s in (strip(max(0, y0 - settings.border), y0), strip(y1, min(H, y1 + settings.border))) if s is not None]
        if sides:
            bg = sum(sides) / len(sides)
    ys, xs = slice(y0, y1), slice(x0, x1)
    inner = levels(ys, xs)[~w.padding[ys, xs]]
    n = int(inner.size)
    if n == 0:
        return Measured(inside, 0, 0.0, None, 0.0, 0)
    total = float(np.cumsum(inner)[-1])   # one after another, as the Mac adds them (np.sum adds in pairs)
    saturated = int(np.count_nonzero(inner <= 0 if bands_dark else inner >= top))

    def stored(v: float) -> float:   # a white-is-zero file's own number
        return top - v if scale.inverted else v

    base = bg if bg is not None else (top if bands_dark else 0.0)   # no background: measured from the empty end of the scale
    signal = base * n - total if bands_dark else total - base * n
    return Measured(inside, n, stored(total / n), None if bg is None else stored(bg), signal, saturated)


def measure_all(p: GelProject, working: Callable[[Optional[int]], object]) -> list[BoxMeasurement]:
    """Every box measured, in the order they are listed. working: a gel's WorkingImage (None = the gel with the lanes),
    or None when it can't be read; a box on such a gel is left out."""
    out = []
    for i, box in enumerate(p.measure.boxes):
        if box.strip is not None and not 1 <= box.strip <= len(p.strips):
            continue
        w = working(box.strip)
        if w is None:
            continue
        dark = p.strips[box.strip - 1].display.bands_dark if box.strip is not None else p.display.bands_dark
        m = measure(box.rect, w, dark, p.measure)
        out.append(BoxMeasurement(box.name, box.strip, box_lane(p, box, w.width, w.height), m.rect, m.area, m.mean,
                                  m.background, m.signal, m.saturated, i))
    return out


# -- loading control


def loading_row(rows: list[BoxMeasurement], index: int) -> set[int]:
    """The boxes (places in p.measure.boxes) that go with box index as one loading control: those of its name, or without a name the
    row of bands it is in on its gel, at most one a lane, followed from lane to lane so a row that slopes or smiles stays one row.
    rows: every box measured."""
    start = next((m for m in rows if m.index == index), None)
    if start is None:
        return {index}
    if start.name:
        return {m.index for m in rows if m.name == start.name}
    out = {index}
    others = [m for m in rows if m.index != index and m.strip == start.strip and m.lane is not None and m.lane != start.lane and not m.name]

    def middle(m: BoxMeasurement) -> float:
        return (m.rect.y0 + m.rect.y1) / 2

    for step in (1, -1):
        last = start
        for lane in sorted({m.lane for m in others if (m.lane - (start.lane or 0)) * step > 0}, reverse=step < 0):
            following = min((m for m in others if m.lane == lane), key=lambda m: abs(middle(m) - middle(last)))
            if abs(middle(following) - middle(last)) <= max(following.rect.height, last.rect.height) * 0.75:
                out.add(following.index)
                last = following
    return out


def _controls(p: GelProject) -> set[int]:
    return {i for i, b in enumerate(p.measure.boxes) if b.is_loading}


def _controls_by_lane(rows: list[BoxMeasurement], controls: set[int]) -> dict[int, list[BoxMeasurement]]:
    out: dict[int, list[BoxMeasurement]] = {}
    for m in rows:
        if m.index in controls and m.lane is not None:
            out.setdefault(m.lane, []).append(m)
    return out


def normalized(p: GelProject, rows: list[BoxMeasurement]) -> dict[int, tuple[float, float]]:
    """(its lane's loading control, its signal divided by that) for each box, by its place in p.measure.boxes. A box has none when its
    lane has no loading control, or more than one, or one whose signal isn't above zero: a number that can't be stood by is not
    given. Loading controls have none themselves."""
    controls = _controls(p)
    by_lane = _controls_by_lane(rows, controls)
    out = {}
    for m in rows:
        c = by_lane.get(m.lane, []) if m.lane is not None and m.index is not None and m.index not in controls else []
        if len(c) == 1 and c[0].signal > 0:
            out[m.index] = (c[0].signal, m.signal / c[0].signal)
    return out


def loading_notes(p: GelProject, rows: list[BoxMeasurement]) -> list[str]:
    """What to know before using normalized, a sentence each. Empty without a loading control."""
    controls = _controls(p)
    if not controls:
        return []
    has = _controls_by_lane(rows, controls)
    targets = [m for m in rows if m.index not in controls]
    wanted = sorted({m.lane for m in targets if m.lane is not None})

    def lanes(l: list[int]) -> str:
        return ("lane " if len(l) == 1 else "lanes ") + ", ".join(map(str, l))

    single = {n: has[n][0] for n in wanted if len(has.get(n, [])) == 1}
    without, twice = [n for n in wanted if n not in has], [n for n in wanted if len(has.get(n, [])) > 1]
    low, full = [n for n in single if single[n].signal <= 0], [n for n in single if single[n].saturated > 0]
    out = []
    if without:
        out.append(f"No loading control in {lanes(without)}, so nothing there is normalized.")
    if twice:
        out.append(f"More than one loading control in {lanes(twice)}, so nothing there is normalized.")
    if low:
        out.append(f"The loading control in {lanes(low)} has no signal above the background, so nothing there is normalized.")
    if full:
        out.append(f"The loading control is saturated in {lanes(full)}: the normalized values there are too high.")
    # the two channels of one scan are one membrane; anything else is another
    if any(t.lane in single and single[t.lane].strip != t.strip and not _linked(p, t.strip, single[t.lane].strip) for t in targets):
        out.append("The loading control is on another gel than some bands: that assumes both gels got the same amount in each lane.")
    return out


# -- the lane a box is in


def _linked(p: GelProject, a: Optional[int], b: Optional[int]) -> bool:
    """Whether gels a and b (None = the gel with the lanes) are linked: the channels of one scan, or an overlay and its scans."""
    from . import links   # (it imports this module)
    group = links.group_of(p, a)
    return group is not None and (b or 0) in group.members


def box_lane(p: GelProject, box: BandBox, width: int, height: int) -> Optional[int]:
    """The lane (numbered across the figure) the centre of box is in, if any."""
    cx, cy = (box.rect.x0 + box.rect.x1) / 2, (box.rect.y0 + box.rect.y1) / 2
    if p.is_side_by_side:
        g = geometry(p, width, height, box.strip)
        local = g.lane_at(cx, cy) if g is not None else None
        if local is None:
            return None
        before = 0
        for k in p.stack_order:
            if k == box.strip:
                return before + local
            before += len(p.lanes_of(k).centers)
        return None
    # the lanes as their dividers lean, at the box's own row
    g = _lane_shape(p, box.strip, width, height)
    if g is not None:
        return g.lane_at(cx, cy)
    # stacked gels share the lanes of the gel with the lanes, through each gel's alignment
    x = cx
    if box.strip is not None:
        shift, scale = p.lane_alignment(box.strip)
        if scale == 0:
            return None
        x = (cx - shift) / scale
    half = p.lanes.width / 2
    if half <= 0:
        return None
    for i, c in enumerate(p.lanes.centers):
        if abs(c - x) <= half:
            return i + 1
    return None


def _safe_int(v: float) -> int:
    """Swift's safeInt: toward zero, a number that isn't one is 0, and nothing too large."""
    return 0 if math.isnan(v) else int(max(-9e15, min(9e15, v)))


# Single precision throughout, in the Mac's order of adding, so a proposed box is the same to the pixel.


def _smooth(x: np.ndarray) -> np.ndarray:
    """A Gaussian of 2 px along x, mirrored at the ends."""
    if len(x) < 2:
        return x
    k = np.array([math.exp(-0.5 * (j * j) / 4) for j in range(-8, 9)], dtype=np.float32)
    k = k / np.cumsum(k, dtype=np.float32)[-1]
    padded = np.pad(x.astype(np.float32), 8, mode="symmetric")
    out = np.zeros(len(x), dtype=np.float32)
    for j in range(17):
        out += k[j] * padded[j:j + len(x)]
    return out


def _band_peaks(prof: np.ndarray, prominence, distance: Optional[int] = None) -> list[tuple[int, float, float]]:
    """(index, left, right) of each peak at least that prominent, left and right where it is down to half its prominence."""
    idx, props = find_peaks(prof, prominence=0, distance=distance)
    out = []
    for i, prom, lb, rb in zip(idx, props["prominences"].astype(np.float32), props["left_bases"], props["right_bases"]):
        if not prom >= prominence:
            continue
        h = prof[i] - prom * np.float32(0.5)
        a = b = int(i)
        while lb < a and h < prof[a]:
            a -= 1
        while b < rb and h < prof[b]:
            b += 1
        left = a + (float((h - prof[a]) / (prof[a + 1] - prof[a])) if prof[a] < h else 0.0)
        right = b - (float((h - prof[b]) / (prof[b - 1] - prof[b])) if prof[b] < h else 0.0)
        out.append((int(i), left, right))
    return out


def propose_box(dark: np.ndarray, x: float, y: float, lane: Optional[tuple[float, float]], window: float = 25) -> Optional[PixelRect]:
    """A box around the band under a click at (x, y) on a gel's signal map: three times the band's half-maximum height, and
    across the columns until the band is down to 2 % of its strongest, so the border the background comes from lies clear of
    the band's tail. No side passes the valley between the band and the next one, and the box stays inside lane (centre and
    width) when there is one. None when nothing band-like is there. A proposal, for the user to adjust."""
    if not (math.isfinite(x) and math.isfinite(y)):
        return None
    H, W = dark.shape
    lane_width = lane[1] if lane else 60
    half = max(3.0, lane_width * 0.25)
    cx = lane[0] if lane else x
    c0, c1 = max(0, _safe_int(cx - half)), min(W, _safe_int(cx + half) + 1)
    pad = _safe_int(window) + 40
    r0, r1 = max(0, _safe_int(y) - pad), min(H, _safe_int(y) + pad + 1)
    if not (c0 < c1 and r1 - r0 > 5):
        return None
    # means added one after another in single precision, as the Mac does
    prof = np.cumsum(dark[r0:r1, c0:c1], axis=1, dtype=np.float32)[:, -1] / np.float32(c1 - c0)
    f32 = np.float32
    prof = _smooth(prof)
    top = prof.max()
    if not top > 2:
        return None
    local = y - r0
    best = None
    peaks = _band_peaks(prof, max(f32(1.5), f32(0.12) * top), distance=6)
    for i, l, r in peaks:
        d = 0.0 if l <= local <= r else abs((l + r) / 2 - local)
        if d <= window and (best is None or d < best[0]):
            best = (d, l, r, i)
    if best is None:
        return None
    _, bl, br, peak = best
    mid, fw = r0 + (bl + br) / 2, max(2.0, br - bl)
    y0, y1 = max(0, math.floor(mid - 1.5 * fw)), min(H, math.ceil(mid + 1.5 * fw) + 1)
    # the next band each way (a weak one counts when it is past this one's half height), and the lowest row before it
    others = [i for i, _, _ in peaks if i != peak]
    others += [i for i, _, _ in _band_peaks(prof, max(f32(1.5), f32(0.04) * top)) if i < bl or i > br]
    above, below = [i for i in others if i < peak], [i for i in others if i > peak]
    if above:
        y0 = max(y0, r0 + max(above) + int(np.argmin(prof[max(above):peak + 1])))
    if below:
        y1 = min(y1, r0 + peak + int(np.argmin(prof[peak:min(below) + 1])) + 1)

    # across: the mean of the band's half-maximum rows, walked out from its strongest column until it is back near the floor
    b0, b1 = max(0, math.floor(r0 + bl)), min(H, math.ceil(r0 + br) + 1)
    lim0 = max(0, _safe_int(lane[0] - lane[1] * 0.6) if lane else _safe_int(x - 150))
    lim1 = min(W, (_safe_int(lane[0] + lane[1] * 0.6) if lane else _safe_int(x + 150)) + 1)
    if not (b0 < b1 and lim0 < lim1):
        return None
    across = np.cumsum(dark[b0:b1, lim0:lim1], axis=0, dtype=np.float32)[-1] / np.float32(b1 - b0)
    across = _smooth(across)
    seed0, seed1 = max(lim0, _safe_int(cx - half)), min(lim1 - 1, _safe_int(cx + half))
    if seed0 > seed1:
        return None
    peak_x = seed0
    for xx in range(seed0, seed1 + 1):
        if across[xx - lim0] > across[peak_x - lim0]:
            peak_x = xx
    floor = across.min()
    height = across[peak_x - lim0] - floor
    cut = floor + f32(0.02) * height

    def edge(step: int) -> tuple[int, bool]:
        """The column where the band ends that way: down to the cut, or (True) the valley before something that rises again (a dip
        inside the band, above half its height, isn't one)."""
        at = lowest = peak_x
        while lim0 <= at + step < lim1 and across[at - lim0] > cut:
            at += step
            v = across[at - lim0]
            if v < across[lowest - lim0]:
                lowest = at
            low = across[lowest - lim0]
            if low < floor + f32(0.5) * height and v > low + f32(0.12) * height:
                return lowest, True
        return at, False

    (left, left_valley), (right, right_valley) = edge(-1), edge(1)
    x0, x1 = max(0, left - (0 if left_valley else 1)), min(W, right + (1 if right_valley else 2))
    if not (x1 > x0 and y1 > y0):
        return None
    return PixelRect(float(x0), float(y0), float(x1), float(y1))


def lane_columns_at(p: GelProject, strip: Optional[int], x: float, y: float, width: int, height: int) -> Optional[tuple[float, float]]:
    """The lane under a point of gel strip, as its centre column and width in that gel's own pixels."""
    lane = box_lane(p, BandBox(PixelRect(x, y, x, y), strip), width, height)
    line = None if lane is None else lane_line(p, strip, lane, width, height)
    return None if line is None else (line.x + line.lean * y, line.width)


def add_box_at_band(p: GelProject, dark: np.ndarray, x: float, y: float, strip: Optional[int],
                    name: Optional[str] = None) -> Optional[BandBox]:
    """Proposes a box around the band under (x, y) of gel strip (dark is that gel's signal map) and adds it, marked as
    found. None when there is no band there."""
    lane = lane_columns_at(p, strip, x, y, dark.shape[1], dark.shape[0])
    r = propose_box(dark, x, y, lane)
    if r is None:
        return None
    return add_box(p, r, strip, name, "found", dark.shape[1], dark.shape[0])


def add_box(p: GelProject, rect: PixelRect, strip: Optional[int], name: Optional[str] = None, source: Optional[str] = None,
            width: int = 0, height: int = 0) -> Optional[BandBox]:
    """Adds a box (whole pixels, kept inside a width x height gel). None when it has no area there."""
    if strip is not None and not 1 <= strip <= len(p.strips):
        return None
    r = fitted(rect, width, height)
    if r is None:
        return None
    box = BandBox(r, strip, name if name is not None and name.strip() else None, source)
    p.measure.boxes.append(box)
    return box


def fitted(rect: PixelRect, width: int, height: int) -> Optional[PixelRect]:
    """rect on whole pixels inside the gel, at least one pixel each way; None when it isn't a box at all."""
    if not _is_sane_box(rect) or width <= 0 or height <= 0:
        return None
    x0, y0 = min(max(sround(rect.x0), 0.0), width - 1.0), min(max(sround(rect.y0), 0.0), height - 1.0)
    x1, y1 = min(max(sround(rect.x1), x0 + 1), float(width)), min(max(sround(rect.y1), y0 + 1), float(height))
    return PixelRect(x0, y0, x1, y1)


def sample_name(p: GelProject, lane: int) -> str:
    """What is in a lane (numbered across the figure, as the labels are), read off its labels from the top row down: the lane's own
    label in each row of lane labels, and in each row of groups the label over it, as "10 µM, L". A row's title follows its text;
    blank labels are left out, and a label of several lines is put on one. Empty for a lane without labels."""
    count = p.lane_count
    if not 1 <= lane <= count:
        return ""

    def plain(s: str) -> str:
        return " ".join(s.split())

    out = []
    for row in reversed(p.rows):   # rows are listed from the gel upward
        if row.type == "groups":   # (a group that names a lane there isn't any more isn't in the figure)
            over = (plain(g.text) for g in row.groups if g.first <= lane <= g.last <= count)
            text = next((t for t in over if t), "")
        else:
            text = plain(row.labels[lane - 1]) if lane <= len(row.labels) else ""
        if text:
            title = plain(row.name or "")
            out.append(f"{text} {title}" if title else text)
    return ", ".join(out)


def measurements_csv(rows: list[BoxMeasurement], p: GelProject) -> str:
    """The measurements as CSV (one row per box), with a header row. sample is what the lane's labels say. Stored values are the
    image file's own numbers. With a loading control three more columns say which boxes are it, and give each other box's lane
    control and its signal divided by that."""
    def cell(s: str) -> str:
        return '"' + s.replace('"', '""') + '"' if any(c in s for c in ',"\n\r') else s

    def num(v: float) -> str:
        r = sround(v * 100) / 100   # stored values are whole numbers; two decimals carry a mean or a median
        return str(int(r)) if r == sround(r) and abs(r) < 1e15 else f"{r:.2f}"

    controls, normal = _controls(p), normalized(p, rows)
    out = ["name,gel,lane,sample,x0,y0,x1,y1,area_px,mean,background,signal,saturated_px,background_method"
           + (",loading_control,loading_signal,normalized" if controls else "")]
    for m in rows:
        gel = "" if not p.strips else str(p.position_of(m.strip) + 1)
        cells = [cell(m.name or ""), gel, "" if m.lane is None else str(m.lane),
                 "" if m.lane is None else cell(sample_name(p, m.lane)), num(m.rect.x0), num(m.rect.y0),
                 num(m.rect.x1), num(m.rect.y1), str(m.area), num(m.mean),
                 "" if m.background is None else num(m.background), num(m.signal), str(m.saturated),
                 cell("none" if m.background is None else p.measure.method)]
        if controls:
            loading, value = normal.get(m.index, (None, None))
            cells += ["yes" if m.index in controls else "", "" if loading is None else num(loading),
                      "" if value is None else f"{value:.6g}"]
        out.append(",".join(cells))
    return "\n".join(out) + "\n"


# -- boxes follow their gel


def boxes_half_turn(p: GelProject, strip: Optional[int], w: float, h: float) -> None:
    """A half turn of gel strip (w x h): its boxes turn with it."""
    for b in p.measure.boxes:
        if b.strip == strip:
            r = b.rect
            b.rect = PixelRect(w - r.x1, h - r.y1, w - r.x0, h - r.y0)


def boxes_mirror(p: GelProject, strip: Optional[int], left_right: bool, w: float, h: float) -> None:
    """A mirror of gel strip: left-right or top-bottom."""
    for b in p.measure.boxes:
        if b.strip == strip:
            r = b.rect
            b.rect = PixelRect(w - r.x1, r.y0, w - r.x0, r.y1) if left_right else PixelRect(r.x0, h - r.y1, r.x1, h - r.y0)


def boxes_rotate(p: GelProject, strip: Optional[int], delta: float, width: int, height: int) -> None:
    """A rotation of gel strip by delta degrees about its centre (as rotate_marks): each box keeps its size and its centre
    goes with the picture, to a thousandth of a pixel (rounding to whole pixels here would add up over many small steps)."""
    if not math.isfinite(delta) or abs(delta) <= 1e-9:
        return
    t = delta * math.pi / 180
    c, s = math.cos(t), math.sin(t)

    def fine(v: float) -> float:
        return sround(v * 1000) / 1000

    for b in p.measure.boxes:
        if b.strip != strip:
            continue
        r = b.rect
        # the box's centre from the picture's (box edges run from 0 to width)
        mx, my = (r.x0 + r.x1 - width) / 2, (r.y0 + r.y1 - height) / 2
        x0, y0 = fine(r.x0 + c * mx + s * my - mx), fine(r.y0 - s * mx + c * my - my)
        b.rect = PixelRect(x0, y0, fine(x0 + r.x1 - r.x0), fine(y0 + r.y1 - r.y0))
