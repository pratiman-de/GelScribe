"""What the command line and the app say of an edit that did less than was asked, the same sentences as the Mac app's (EditNotes)."""
from __future__ import annotations

import math
from typing import Optional

from .model import GelProject, PixelRect, format_size

#: ticks_without_size counts every gel's ticks
EVERY_GEL = object()


def inline(sentence: str) -> str:
    """A sentence after "warning: " or "gelscribe: "."""
    return sentence[:1].lower() + sentence[1:]


def _corners(r: PixelRect) -> str:
    return ",".join(format_size(v) for v in (r.x0, r.y0, r.x1, r.y1))


def _ordered(r: PixelRect) -> PixelRect:
    return PixelRect(min(r.x0, r.x1), min(r.y0, r.y1), max(r.x0, r.x1), max(r.y0, r.y1))


def is_outside(r: PixelRect, width: int, height: int) -> bool:
    """Whether no part of r is on a gel of width × height pixels."""
    r = _ordered(r)
    return r.x1 <= 0 or r.y1 <= 0 or r.x0 >= width or r.y0 >= height


def outside_message(what: str, r: PixelRect, width: int, height: int) -> str:
    return f"{what} {_corners(r)} is outside the gel, which is {width}×{height} px."


def clipped(what: str, asked: PixelRect, got: PixelRect, width: int, height: int) -> Optional[str]:
    """What to say when asked reached past the gel and was cut to got; None when all of it is on the gel."""
    a = _ordered(asked)
    if a.x0 >= 0 and a.y0 >= 0 and a.x1 <= width and a.y1 <= height:
        return None
    return f"{what} reached past the gel, which is {width}×{height} px, so it was cut to {_corners(got)}."


def same_dividers(xs: list) -> Optional[str]:
    """Two dividers in one place make a lane with no width. The message, or None when every divider has its own place."""
    s = sorted(xs)
    for a, b in zip(s, s[1:]):
        if b - a < 1:
            return f"Two dividers are at the same place (x {format_size(a)}). Give one x for each gap between lanes."
    return None


def ticks_without_size(p: GelProject, only_gel=EVERY_GEL) -> Optional[str]:
    """How many ticks got no size from the ladder's list, of one gel (None = the gel with the lanes) or of every gel; None when none."""
    l = p.ladder
    if l is None:
        return None
    bare = sum(1 for b in l.bands if b.size is None and not b.ignore and p.is_in_figure(b.strip, b.y)
               and (only_gel is EVERY_GEL or b.strip == only_gel))
    if not bare:
        return None
    start = f"{bare} tick{'' if bare == 1 else 's'} got no size: "
    if not l.sizes:
        return start + "the ladder has no size list yet."
    return start + f"the ladder's list has {len(l.sizes)} size{'' if len(l.sizes) == 1 else 's'}."


def fit_problem(p: GelProject) -> Optional[str]:
    """Why a crop to fit had less to go by than it needs; None when the gel has lanes."""
    if p.lanes.dividers:
        return None
    sized = p.ladder is not None and any(not b.ignore and b.size is not None and b.strip is None for b in p.ladder.bands)
    return "There are no lane dividers yet, so the crop to fit kept the gel's full width" + ("." if sized else " and height.")


def carried_note(n: int) -> Optional[str]:
    """What to say of the n names a scheme without positions carried over, None for none."""
    if n < 1:
        return None
    return ("1 band name was carried over at its old row. Move it to its band on this gel." if n == 1
            else f"{n} band names were carried over at their old rows. Move them to their bands on this gel.")


def checked_crop(r: PixelRect, width: int, height: int) -> tuple[Optional[PixelRect], Optional[str]]:
    """A crop someone asked for, against a gel of width×height (its image after its quarter turns): the part of it inside the image,
    with a note when some of it lay outside. Wholly outside the image (or not numbers) there is no crop, and the note says why. For the
    gel with the lanes and the others alike; it changes nothing itself."""
    from .ops import crop_message
    if not all(math.isfinite(v) for v in (r.x0, r.y0, r.x1, r.y1)) or width <= 0 or height <= 0:
        return None, crop_message(width, height)
    a = _ordered(r)
    if a.x0 >= width or a.y0 >= height or a.x1 <= 0 or a.y1 <= 0:
        return None, f"That crop is outside the image, which is {width}×{height} px. " + crop_message(width, height)
    inside = a.normalized(width, height)
    if a.x0 >= 0 and a.y0 >= 0 and a.x1 <= width and a.y1 <= height:
        return inside, None
    return inside, f"Part of that crop was outside the image ({width}×{height} px), so it was cut to {_corners(inside)}."
