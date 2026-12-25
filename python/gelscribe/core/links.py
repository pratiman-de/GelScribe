"""Linked gels. An overlay and the two gray scans it was made from are one membrane, so while the overlay's linked is on the three
share their geometry: change it on any one and the other two follow. The same rules as the Mac app's Links.swift.

The group: a linked overlay gel and the gels whose image names equal its overlay.red and overlay.green (compared as the disk compares
file names: package.name_key). A gel that is no longer in the project drops out; with neither left there is no group. A gel is in one
group at most: when two linked overlays name the same gel, the first overlay in strips order has it.

Two channels of one scan (the 700 and 800 of a LI-COR scan) are linked the same way without an overlay: a gel's same_scan_as names the
other gel's image file.

Shared: the quarter turns, the flip, the rotation, the crop and the ladder ticks; stacked top to bottom also the sideways shift and
the stretch; side by side also the lanes.

A change is passed on by doing the same operation to the other members (ops.turn, flip, set_rotation, set_strip_rotation), so each
gel's own ticks, names, dividers and boxes move with it exactly as when that gel alone is changed.

In here a gel is a number: 0 = the gel with the lanes, k = strips[k - 1]. The functions the rest of the program calls take None for
the gel with the lanes, as everywhere else."""
from __future__ import annotations

import copy
import uuid
from dataclasses import dataclass, field
from pathlib import PurePath
from typing import Callable, Optional

from . import ops
from .model import GelProject, LadderBand, Lanes, PixelRect, format_size, sround

#: file size of a gel (None = the gel with the lanes) before its quarter turns, or None when it isn't known
FileSize = Callable[[Optional[int]], Optional[tuple]]

LINK_HELP = ("The two scans and the overlay share one crop, rotation, turn and flip. In a top-to-bottom figure they also share the "
             "shift and stretch.")
SAME_SCAN_HELP = ("For two channels of one membrane (700 and 800): they line up pixel for pixel, so a ladder band is at the same "
                  "place in both.")

ORIENTATION, ROTATION, CROP, PLACE = "orientation", "rotation", "crop", "place"


def _name_key(name: str) -> str:
    from .package import name_key   # (package imports this module)
    return name_key(name)


def _g(gel: Optional[int]) -> int:
    return gel or 0


def _k(g: int) -> Optional[int]:
    return g or None


def number_list(n: list) -> str:
    """"1", "1 and 2", "1, 2 and 3"."""
    return str(n[0]) if len(n) == 1 else ", ".join(map(str, n[:-1])) + (f" and {n[-1]}" if n else "")


def gels_phrase(n: list) -> str:
    return ("gel " if len(n) == 1 else "gels ") + number_list(n)


class LinkError(Exception):
    """Members keep their original pixels, so the group can't be rotated (gels: their numbers from the top, smallest first)."""

    def __init__(self, gels: list):
        self.gels = gels
        super().__init__(
            f"Gel {gels[0]} keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel "
            f"{gels[0]} first." if len(gels) == 1 else
            f"Gels {number_list(gels)} keep their original pixels, so the linked gels can't be rotated. Turn off Keep original pixels "
            "for those gels first.")


@dataclass
class LinkGroup:
    #: the overlay's number in strips; None for channels of one scan linked without an overlay
    overlay: Optional[int]
    #: the red gel, then the green one, those in the project (0 = the gel with the lanes); without an overlay, the gel the others name
    sources: list
    #: the gels that joined by naming a member as the same scan
    scans: list = field(default_factory=list)

    @property
    def members(self) -> list:
        return self.sources + ([self.overlay] if self.overlay is not None else []) + self.scans

    @property
    def reference(self) -> int:
        """The gel the others are made like when the link is turned on: the gel with the lanes when it is a member, else the red gel,
        else the green one; or the gel named as the same scan."""
        return 0 if 0 in self.members else self.sources[0]


# ---------------------------------------------------------------------------------------------------- who is linked


def _order(p: GelProject) -> list:
    return [_g(k) for k in p.stack_order]


def _pos(p: GelProject, g: int) -> int:
    return p.position_of(_k(g))


def _strict(p: GelProject, g: int) -> bool:
    return p.is_strict(_k(g))


def _image(p: GelProject, g: int) -> str:
    return p.strips[g - 1].image if g else p.image


def _find(p: GelProject, name: str, but: int) -> Optional[int]:
    """The gel whose image is name, leaving strip `but` out (0 leaves none out); None when no gel has it."""
    key = _name_key(name)
    if key == _name_key(p.image):
        return 0
    return next((i + 1 for i, s in enumerate(p.strips) if i + 1 != but and _name_key(s.image) == key), None)


def _named(p: GelProject, g: int) -> Optional[int]:
    """The gel gel g names as the same scan, when that gel is in the project."""
    name = p.strips[g - 1].same_scan_as if 1 <= g <= len(p.strips) else (p.same_scan_as if g == 0 else None)
    if name is None:
        return None
    other = _find(p, name, g)
    return None if other == g else other


def has_linked_overlay(p: GelProject) -> bool:
    return any(s.overlay is not None and s.overlay.linked for s in p.strips)


def has_links(p: GelProject) -> bool:
    return p.same_scan_as is not None or any(s.same_scan_as is not None for s in p.strips) or has_linked_overlay(p)


def _overlay_groups(p: GelProject) -> list:
    taken: set = set()
    out = []
    for i, s in enumerate(p.strips):
        k = i + 1
        if s.overlay is None or not s.overlay.linked or k in taken:
            continue
        sources: list = []
        for name in (s.overlay.red, s.overlay.green):
            g = _find(p, name, k)
            if g is not None and g not in taken and g not in sources:
                sources.append(g)
        if sources:
            taken.update([k, *sources])
            out.append(LinkGroup(k, sources))
    return out


def link_groups(p: GelProject) -> list:
    """Every linked overlay's group, in strips order, then the groups of channels of one scan. A gel that names another as the same
    scan joins that gel's group (or the other way round), or the two make a new one; when both are already in two different groups
    the link is left out."""
    out = _overlay_groups(p)
    for g in range(len(p.strips) + 1):
        other = _named(p, g)
        if other is None:
            continue
        a = next((x for x in out if other in x.members), None)
        b = next((x for x in out if g in x.members), None)
        if a is None and b is None:
            out.append(LinkGroup(None, [other], [g]))
        elif b is None:
            a.scans.append(g)
        elif a is None:
            b.scans.append(other)
    return out


def group_of(p: GelProject, gel: Optional[int]) -> Optional[LinkGroup]:
    return next((x for x in link_groups(p) if _g(gel) in x.members), None)


def linked_gels(p: GelProject) -> set:
    """Every gel that is linked with another (0 = the gel with the lanes)."""
    return {m for x in link_groups(p) for m in x.members} if has_links(p) else set()


def scan_groups(p: GelProject) -> list:
    """The gels that are channels of one scan (whichever names the other), each scan's from the top, as None or strip numbers;
    overlays aside."""
    out: list = []
    for g in _order(p):
        other = _named(p, g)
        if other is None:
            continue
        joined = [x for x in out if g in x or other in x]
        out = [x for x in out if not (g in x or other in x)]
        every = [m for x in joined for m in x]
        every += [m for m in dict.fromkeys((g, other)) if m not in every]
        out.append(sorted(every, key=lambda m: _pos(p, m)))
    return [[_k(m) for m in x] for x in sorted(out, key=lambda x: _pos(p, x[0]))]


def link_partners(p: GelProject, k: int) -> list:
    """The red and green gels overlay k links (or would, were it linked), red first, as None or strip numbers."""
    if not 1 <= k <= len(p.strips) or p.strips[k - 1].overlay is None:
        return []
    q = p.copy()
    q.strips[k - 1].overlay.linked = True
    return next(([_k(g) for g in x.sources] for x in link_groups(q) if x.overlay == k), [])


def link_title(p: GelProject, k: int) -> Optional[str]:
    """The switch's title for overlay k: "Same crop and rotation as gels 1 and 2" (counted from the top); None (no switch) when both
    are gone, or k isn't an overlay."""
    n = [p.position_of(g) + 1 for g in link_partners(p, k)]
    return "Same crop and rotation as " + gels_phrase(n) if n else None


def link_note(p: GelProject, gel: Optional[int]) -> Optional[str]:
    """What a linked gel's row in the Gels list says; None for a gel that isn't linked."""
    group = group_of(p, gel)
    if group is None:
        return None
    others = sorted(_pos(p, m) + 1 for m in group.members if m != _g(gel))
    if not others:
        return None
    scan = group.overlay is None or bool(group.scans)
    return ("Linked: crop, rotation, ladder ticks and lanes follow " if scan
            else "Linked: crop, rotation, turn and flip follow ") + gels_phrase(others)


def rotation_problem(p: GelProject, gel: Optional[int]) -> Optional[str]:
    """Why a gel can't be rotated because it is linked with gels that keep their original pixels, or None."""
    group = group_of(p, gel)
    keeping = sorted(_pos(p, m) + 1 for m in group.members if _strict(p, m)) if group is not None else []
    return str(LinkError(keeping)) if keeping else None


def strict_problem(p: GelProject, gel: Optional[int]) -> Optional[str]:
    """Why Keep original pixels can't be turned on for a gel (None = the gel with the lanes, whose setting also counts for gels
    without their own): it is linked to gels that are rotated. None when it can, or is on already."""
    if not has_links(p) or p.is_strict(gel) or (gel is not None and not 1 <= gel <= len(p.strips)):
        return None
    on = p.copy()
    if gel is not None:
        on.strips[gel - 1].strict = True
    else:
        on.strict = True
    for group in link_groups(p):
        turned = [m for m in group.members if not _strict(p, m) and _strict(on, m)]
        angles = [p.strips[m - 1].rotate_deg if m else p.rotate_deg for m in group.members if not _strict(p, m)]
        angle = next((a for a in angles if a != 0), None)
        if not turned or angle is None:
            continue
        who, others = sorted(_pos(p, m) + 1 for m in turned), len(group.members) - len(turned)
        by = f"rotated by {format_size(angle)} degree{'' if abs(angle) == 1 else 's'}."
        to = "linked and" if others == 0 else "linked to a gel that is" if others == 1 else "linked to gels that are"
        return (f"Gel {who[0]} is {to} {by} Set the rotation to 0 or unlink it first, then keep its original pixels." if len(who) == 1
                else f"Gels {number_list(who)} are {to} {by} Set the rotation to 0 or unlink them first, then keep their original pixels.")
    return None


# ---------------------------------------------------------------------------------------------------- passing a change on


def following_links(p: GelProject, before: GelProject, acting: Optional[int], file_size: FileSize) -> GelProject:
    """p (the edit made) with every linked group's members made like the one that changed. before is the project before the edit; gels
    are matched between the two by GelStrip.uid, so an edit that adds, removes or reorders gels is fine.

    For each group: a group that is new (the overlay was just linked or added, or a gel joined it) is made like its reference gel,
    every shared part; otherwise the member whose shared geometry changed is the source and the parts it changed go to the others.
    When more than one member changed, the gel the edit acted on (acting) is the source if it is one of them, else the changed member
    nearest the top; then its turn, flip, crop and placing all go to the others, and its rotation too when that changed. A gel whose
    file size isn't known (its image can't be read) is left as it is.

    Raises LinkError when the group's rotation would become anything but 0 while a member keeps its original pixels; p isn't changed,
    ever. Returns p itself when nothing is linked."""
    if not has_links(p):
        return p
    f = _Follower(p.copy(), before, _g(acting), file_size)
    for group in link_groups(p):
        f.follow(group)
    return f.p


def adopt(p: GelProject, new: GelProject) -> None:
    """Makes p what new is, in place, for whoever holds p."""
    if new is not p:
        p.__dict__.update(new.__dict__)


def drop_links_made_by_removing(p: GelProject, before: GelProject) -> None:
    """After a gel was taken out: a link that did nothing while that gel was there (a second overlay of the same scans, say) would now
    join gels that were never made alike. It is taken off instead, so no other gel changes or is out of line."""
    if not has_links(p):
        return
    old = [{_identity(before, m) for m in x.members} for x in link_groups(before)]

    def together(a: int, b: int) -> bool:
        return any(_identity(p, a) in s and _identity(p, b) in s for s in old)
    for x in link_groups(p):
        if x.overlay is not None and any(not together(x.overlay, s) for s in x.sources):
            p.strips[x.overlay - 1].overlay.linked = False
    for g in _order(p):
        other = _named(p, g)
        if other is None:
            continue
        group = group_of(p, _k(g))
        if group is not None and other in group.members and not together(g, other):
            _set_name(p, g, None)


def _identity(p: GelProject, g: int) -> str:
    """Who a gel is, the same in a copy of the project made before or after an edit."""
    return p.strips[g - 1].uid if g else "lanes"


def _set_name(p: GelProject, g: int, name: Optional[str]) -> None:
    if g:
        p.strips[g - 1].same_scan_as = name
    else:
        p.same_scan_as = name


@dataclass
class _Shared:
    """The shared parts of a gel's geometry, as stored."""
    turn: int
    flip: str
    rotate_deg: float
    crop: tuple
    shift: float
    scale: float


def _shared(p: GelProject, g: int, place: bool) -> _Shared:
    if g:
        s = p.strips[g - 1]
        return _Shared(s.turn, s.flip, s.rotate_deg, (s.top, s.bottom, s.left, s.right), s.shift if place else 0.0,
                       s.scale if place else 1.0)
    c = p.crop
    return _Shared(p.turn, p.flip, p.rotate_deg, (c.x0, c.y0, c.x1, c.y1) if c is not None else (), p.main_shift if place else 0.0, 1.0)


def _mirrors(flip: str) -> tuple:
    """(left-right, top-bottom)"""
    return flip in ("horizontal", "both"), flip in ("vertical", "both")


def orientation_steps(t0: int, f0: str, t1: int, f1: str) -> tuple:
    """The quarter turns, then the mirrors as shown (left-right, top-bottom), that take a gel turned t0 and mirrored f0 to turned t1
    and mirrored f1, the way ops.turn and ops.flip change them. There is exactly one such sequence."""
    q = (t1 - t0) % 4
    a = _mirrors(f0)
    if q % 2:
        a = (a[1], a[0])
    b = _mirrors(f1)
    return q, a[0] != b[0], a[1] != b[1]


def _ticks(p: GelProject, g: int) -> list:
    """Gel g's ladder ticks, top to bottom."""
    return sorted((b for b in (p.ladder.bands if p.ladder is not None else []) if _g(b.strip) == g), key=lambda b: b.y)


def _tick(b: LadderBand) -> tuple:
    """What one tick says, whatever its uid and gel: its row, size, guess, skip and note."""
    return b.y, b.size, b.ignore, b.auto, b.note or ""


def _tick_key(p: GelProject, g: int) -> list:
    return [_tick(b) for b in _ticks(p, g)]


def _new_id() -> str:
    return uuid.uuid4().hex


def _sort_ticks(p: GelProject) -> None:
    if p.ladder is not None:
        p.ladder.bands.sort(key=lambda b: p.stack_key(b.strip, b.y))


def copy_ticks(p: GelProject, source: Optional[int], targets: list) -> None:
    """Gives each of targets the ticks of gel source, row for row."""
    _copy_ticks(p, _g(source), [_g(t) for t in targets])


def _copy_ticks(p: GelProject, source: int, targets: list) -> None:
    if p.ladder is None:
        return
    frm = _ticks(p, source)
    for t in targets:
        had = _ticks(p, t)
        p.ladder.bands = [b for b in p.ladder.bands if _g(b.strip) != t]
        for i, b in enumerate(frm):
            c = copy.copy(b)
            c.uid = had[i].uid if i < len(had) else _new_id()
            c.strip = _k(t)
            p.ladder.bands.append(c)
    _sort_ticks(p)


def _has_lanes(l: Lanes) -> bool:
    return bool(l.centers or l.dividers)


class _Follower:
    def __init__(self, p: GelProject, before: GelProject, acting: int, file_size: FileSize):
        self.p, self.before, self.acting, self.file_size = p, before, acting, file_size
        self.sizes: dict = {}   # (each file's header is read once)
        self.was_at = {_identity(before, g): g for g in range(len(before.strips) + 1)}

    # -- little helpers

    def old(self, g: int) -> Optional[int]:
        """The gel g was before the edit; None when it wasn't there."""
        return self.was_at.get(_identity(self.p, g))

    def size(self, g: int) -> Optional[tuple]:
        """Gel g's working-image size now (after its quarter turns)."""
        if g not in self.sizes:
            self.sizes[g] = self.file_size(_k(g))
        s = self.sizes[g]
        if s is None:
            return None
        turn = self.p.strips[g - 1].turn if g else self.p.turn
        return (s[1], s[0]) if turn % 2 else (s[0], s[1])

    def chosen(self, changed: list) -> Optional[int]:
        """Of the members an edit changed, the one it acted on, else the one nearest the top."""
        if not changed:
            return None
        return self.acting if self.acting in changed else min(changed, key=lambda m: _pos(self.p, m))

    # -- one group

    def follow(self, g: LinkGroup) -> None:
        p, before = self.p, self.before
        ids = {_identity(p, m) for m in g.members}
        old = next((s for s in ({_identity(before, m) for m in x.members} for x in link_groups(before)) if ids & s), None)
        fresh = old is None or not ids <= old
        mover = self.geometry(g, fresh)
        self.settle_stretch(g, fresh)
        self.ticks(g, fresh, mover)
        self.lanes(g, fresh, mover)

    def settle_stretch(self, g: LinkGroup, fresh: bool) -> None:
        """While a member keeps its original pixels no member is stretched. Stacked they stay in one place, on whole pixels; side by
        side each gel's top stays where it is. Looked at when the group, a member's setting or its place changed."""
        p, before = self.p, self.before
        if not any(_strict(p, m) for m in g.members):
            return

        def touched(m: int) -> bool:
            o = self.old(m)
            return o is None or _strict(before, o) != _strict(p, m) or _shared(before, o, True) != _shared(p, m, True)
        if not (fresh or before.is_side_by_side != p.is_side_by_side or any(touched(m) for m in g.members)):
            return
        for k in g.members:
            if not k:
                continue
            s = p.strips[k - 1]
            if p.is_side_by_side:
                shift, scale = p.effective_alignment(k)
                size = self.size(k)
                if scale != 1 and size is not None:
                    top = s.used_rows(size[1])[0]
                    s.shift = top - (top - shift) / scale
            else:
                s.shift = sround(s.shift)
            s.scale = 1.0

    def geometry(self, g: LinkGroup, fresh: bool):
        """Returns the member whose edit turned, flipped or rotated the others (for a new group the reference); None when nothing that
        moves marks was passed on."""
        p, before, members = self.p, self.before, g.members
        stacked = not p.is_side_by_side
        # back to top to bottom: every strip starts again at no shift, but the gel with the lanes keeps its place; its scans go with it
        if not fresh and stacked and before.is_side_by_side and 0 in members:
            for k in members:
                if k:
                    p.strips[k - 1].shift, p.strips[k - 1].scale = p.effective_main_shift, 1.0
        if fresh:
            source = g.reference
            parts = {ORIENTATION, ROTATION, CROP, PLACE}
            angle = (0.0 if _strict(p, source) else p.strips[source - 1].rotate_deg) if source else p.effective_rotation
        else:
            def was(m: int) -> Optional[_Shared]:
                o = self.old(m)
                return None if o is None else _shared(before, o, stacked)
            changed = [m for m in members if was(m) is not None and was(m) != _shared(p, m, stacked)]
            source = self.chosen(changed)
            if source is None:
                return None
            a, b = _shared(p, source, stacked), was(source)
            parts = set()
            q, lr, tb = orientation_steps(b.turn, b.flip, a.turn, a.flip)
            # a turn or flip mirrors or clears the crop, and a quarter turn of the gel with the lanes puts it back at shift 0
            if q or lr or tb:
                parts |= {ORIENTATION, CROP, PLACE}
            # a flip changes the angle's sign by itself; anything else is a rotation
            if a.rotate_deg != (-b.rotate_deg if lr != tb else b.rotate_deg):
                parts.add(ROTATION)
            if a.crop != b.crop:
                parts.add(CROP)
            if a.shift != b.shift or a.scale != b.scale:
                parts.add(PLACE)
            if len(changed) > 1:
                parts |= {ORIENTATION, CROP, PLACE}   # the source wins
            angle = a.rotate_deg
        if ROTATION in parts and angle != 0:
            keeping = sorted(_pos(p, m) + 1 for m in members if _strict(p, m))
            if keeping:
                raise LinkError(keeping)
        # the place is the source's as it is now, before any member changes
        place = None
        if stacked and PLACE in parts:
            place = (p.strips[source - 1].shift, p.strips[source - 1].scale) if source else (p.effective_main_shift, 1.0)
            if 0 in members or any(_strict(p, m) for m in members):
                place = (sround(place[0]), 1.0)
        for m in members:
            if self.size(m) is None:
                continue   # a gel that can't be read stays as it is
            if m == source:
                # a new link: the reference's stored angle becomes the one that applies to it (it differs only while it keeps its pixels)
                if fresh:
                    self.rotate(m, angle)
                continue
            if ORIENTATION in parts:
                self.turn_like(m, source)
            if ROTATION in parts:
                self.rotate(m, angle)
            if CROP in parts:
                self.crop_like(m, source)
        # after every crop: a strip that follows the lanes gel's columns reads them through its own place
        if place is not None:
            for m in members:
                if m:
                    p.strips[m - 1].shift, p.strips[m - 1].scale = place
                else:
                    p.main_shift = place[0]
        # side by side a strip's lane centres are those at the top of its rows, as the gel with the lanes' are at the top of its crop
        if CROP in parts:
            for k in members:
                size = self.size(k) if k else None
                if size is not None:
                    p.sync_lane_centers(size[0], size[1], k)
        return source if parts & {ORIENTATION, ROTATION} else None

    def turn_like(self, m: int, source: int) -> None:
        """Turns and mirrors gel m to the source's turn and flip, so its marks go along."""
        target, now = _shared(self.p, source, False), _shared(self.p, m, False)
        q, lr, tb = orientation_steps(now.turn, now.flip, target.turn, target.flip)
        if q:
            ops.turn(self.p, _k(m), q, *self.size(m))
        if lr:
            ops.flip(self.p, _k(m), True, *self.size(m))
        if tb:
            ops.flip(self.p, _k(m), False, *self.size(m))

    def rotate(self, m: int, degrees: float) -> None:
        """Sets gel m's angle, so its marks move by the change that applies to its pixels. A strip's ticks and names turn about the
        ladder lane's place in it, which comes from the lanes of the gel with the lanes: those are taken as they were before the edit
        (as when that strip alone is rotated), even when the gel with the lanes has turned too."""
        p, b, size = self.p, self.before, self.size(m)
        if size is None:
            return
        if m:
            if p.strips[m - 1].rotate_deg == degrees:
                return
            kept = (p.lanes, p.main_shift, p.rotate_deg, p.turn, p.flip)   # (set_strip_rotation changes none of them)
            p.lanes, p.main_shift, p.rotate_deg, p.turn, p.flip = copy.deepcopy(b.lanes), b.main_shift, b.rotate_deg, b.turn, b.flip
            ops.set_strip_rotation(p, m, degrees, *size)
            p.lanes, p.main_shift, p.rotate_deg, p.turn, p.flip = kept
        elif p.rotate_deg != degrees:
            ops.set_rotation(p, degrees, *size)

    def crop_like(self, m: int, source: int) -> None:
        """Gives gel m the source's crop, in its own pixels (the members have images of one size, so the same numbers)."""
        p, size = self.p, self.size(m)
        if size is None:
            return
        w, h = size
        if m:
            s, ms = p.strips[m - 1], self.size(0)
            if source:
                o = p.strips[source - 1]
                t = (o.top, o.bottom, o.left, o.right)
            elif p.crop is not None and ms is not None:   # the crop's whole pixels as the strip's columns and rows
                c = p.effective_crop(*ms)
                t = (c.y0, c.y1, c.x0, c.x1)
            else:
                t = (None, None, None, None)
            s.top, s.bottom, s.left, s.right = t
            # sides that don't fit this gel's image (it should be the same size) mean its whole image, as when a project is loaded
            if not 0 <= (s.top or 0.0) < (h if s.bottom is None else s.bottom) <= h:
                s.top = s.bottom = None
            if not 0 <= (s.left or 0.0) < (w if s.right is None else s.right) <= w:
                s.left = s.right = None
            return
        s = p.strips[source - 1]   # to the gel with the lanes: the columns and rows the strip shows, as its crop
        if s.top is None and s.bottom is None and s.left is None and s.right is None:
            if p.crop is not None:
                p.crop = None
                p.sync_lane_centers(w, h)
            return
        ss = self.size(source)
        if ss is None:
            return
        left, right = s.side_columns(ss[0]) if p.is_side_by_side else p.kept_columns(source, ss[0], w, h)
        top, bottom = s.used_rows(ss[1])
        r = PixelRect(left, top, right, bottom).normalized(w, h)
        if p.effective_crop(w, h) != r:
            p.crop = r
            p.sync_lane_centers(w, h)   # as a crop of the gel with the lanes always does

    # -- ladder ticks

    def ticks(self, g: LinkGroup, fresh: bool, mover: Optional[int]) -> None:
        """Passes the ladder ticks on. A new group: every member gets the reference's (or, when it has none, the first member's that has
        some). Otherwise the ticks one member's edit added, changed or took out are added, changed or taken out on the others; a member
        whose ticks were the same as that one's just gets the same again, and one without any gets them all. A member that had none
        itself takes the others' first, so none are lost. mover: the member whose turn, flip or rotation the others followed."""
        p, before, members = self.p, self.before, g.members
        if fresh:
            have = [m for m in members if _ticks(p, m)]
            if have:
                source = g.reference if g.reference in have else have[0]
                _copy_ticks(p, source, [m for m in members if m != source])
            # each one's ticks are a ladder of their own, also once they are unlinked: the sizes start again from the top
            for m in members:
                if _pos(p, m) != 0:
                    if m:
                        p.strips[m - 1].own_ladder = True
                    else:
                        p.own_ladder = True
            return
        old = self.old   # (every member was there: the group isn't new)
        if mover is not None:
            had_key = _tick_key(before, old(mover))
            _copy_ticks(p, mover, [m for m in members if m != mover and _tick_key(before, old(m)) == had_key])
            return
        source = self.chosen([m for m in members if _tick_key(before, old(m)) != _tick_key(p, m)])
        if source is None or p.ladder is None:
            return
        had, had_key = _ticks(before, old(source)), _tick_key(before, old(source))
        origin = {b.uid: b for b in had}   # each tick now → what it was
        if not had:
            r = next((m for m in [g.reference, *members] if m != source and _ticks(before, old(m))), None)
            if r is not None:
                had, had_key = _ticks(before, old(r)), _tick_key(before, old(r))
                origin = self.join_ticks(had, source)
        now = _ticks(p, source)
        kept = {origin[b.uid].uid for b in now if b.uid in origin}
        for t in members:
            if t == source:
                continue
            theirs = _tick_key(before, old(t))
            if not theirs or theirs == had_key:
                _copy_ticks(p, source, [t])
                continue
            mine = _ticks(p, t)
            for o in had:
                if o.uid not in kept:   # taken out
                    i = next((i for i, b in enumerate(mine) if b.y == o.y), None)
                    if i is not None:
                        del mine[i]
            for b in now:
                was = origin.get(b.uid)
                if was is not None and _tick(was) == _tick(b):
                    continue   # not touched
                c = copy.copy(b)
                c.strip = _k(t)
                i = next((i for i, x in enumerate(mine) if was is not None and x.y == was.y), None)
                if i is None:
                    i = next((i for i, x in enumerate(mine) if x.y == b.y), None)
                if i is not None:
                    c.uid = mine[i].uid
                    mine[i] = c
                else:
                    c.uid = _new_id()
                    mine.append(c)
            p.ladder.bands = [b for b in p.ladder.bands if _g(b.strip) != t] + mine
        _sort_ticks(p)

    def join_ticks(self, group: list, g: int) -> dict:
        """Puts the ticks group (another member's) on gel g, which had none before this edit, among the ones the edit gave it. One on a
        row that has a tick already only counts when its size was chosen; a guessed size is guessed again by its place among them all.
        Returns what each added tick was."""
        p = self.p
        origin, every, guesses = {}, [], set()
        for b in group:
            c = copy.copy(b)
            c.uid, c.strip = _new_id(), _k(g)
            origin[c.uid] = b
            every.append(c)
        for b in _ticks(p, g):
            i = next((i for i, x in enumerate(every) if x.y == b.y), None)
            if i is not None:
                if b.ignore or (b.size is not None and not b.auto):
                    c = copy.copy(b)
                    c.uid = every[i].uid
                    every[i] = c
            else:
                every.append(b)
                if b.auto or (b.size is None and not b.ignore):
                    guesses.add(b.uid)
        sizes = p.ladder.sizes
        if sizes is not None:
            for b in every:
                if b.uid in guesses:
                    above = sum(1 for x in every if not x.ignore and x.y < b.y and p.is_in_figure(_k(g), x.y))
                    b.size = sizes[above] if above < len(sizes) else None
                    b.auto = b.size is not None
        p.ladder.bands = [b for b in p.ladder.bands if _g(b.strip) != g] + every
        _sort_ticks(p)
        return origin

    # -- lanes

    def lanes(self, g: LinkGroup, fresh: bool, mover: Optional[int]) -> None:
        """Side by side every gel has its own lanes, and linked gels the same ones: the reference's for a new group and when the gels
        were just put side by side, afterwards those of the member an edit changed. A member that had none takes the others' first, so
        a divider placed on it adds to them."""
        p, before, members = self.p, self.before, g.members
        if not p.is_side_by_side:
            return

        def give(source: int, to: list) -> None:
            l = p.lanes_of(_k(source))
            for m in to:
                if m != source:
                    p.set_lanes_of(copy.deepcopy(l), _k(m))
        if fresh or not before.is_side_by_side:
            have = [m for m in members if _has_lanes(p.lanes_of(_k(m)))]
            if have:
                give(g.reference if g.reference in have else have[0], members)
            return

        def had(m: int) -> Lanes:
            return before.lanes_of(_k(self.old(m) or 0))
        if mover is not None:
            give(mover, [m for m in members if had(m) == had(mover)])
            return
        source = self.chosen([m for m in members if had(m) != p.lanes_of(_k(m))])
        if source is None:
            return
        new, size = p.lanes_of(_k(source)).dividers, self.size(source)
        if not _has_lanes(had(source)) and new and size is not None:
            r = next((m for m in [g.reference, *members] if m != source and _has_lanes(had(m))), None)
            if r is not None:
                l = copy.deepcopy(had(r))
                l.dividers += [d for d in new if d not in l.dividers]
                l.dividers.sort(key=lambda d: d.x_top + d.x_bottom)
                p.set_lanes_of(l, _k(source))
                p.sync_lane_centers(size[0], size[1], _k(source))
        give(source, members)


# ---------------------------------------------------------------------------------------------------- channels of one scan


def not_overlay_message(n: int) -> str:
    return f"gel {n} is not an overlay, so it has nothing to link."


def same_scan_title(p: GelProject, other: Optional[int]) -> str:
    return f"Same scan as gel {p.position_of(other) + 1}: share crop, rotation, ladder ticks and lanes"


def same_scan_reference(p: GelProject, a: Optional[int], b: Optional[int]) -> Optional[int]:
    """Of two gels linked as the same scan, the one the other is made like: the gel with the lanes when it is one of them, else the one
    higher in the stack. The same whichever gel the link is made from, so linking never overwrites the work done."""
    if a is None or b is None:
        return None
    return a if p.position_of(a) <= p.position_of(b) else b


def same_scan_linked(p: GelProject, gel: Optional[int]):
    """(gel,) for the gel this one is linked with as the same scan, whichever of the two names the other; None when there is none."""
    g = _g(gel)
    other = _named(p, g)
    if other is None:
        other = next((k for k in _order(p) if k != g and _named(p, k) == g), None)
    return None if other is None else (_k(other),)


def same_scan_copy_note(p: GelProject, gel: Optional[int], other: Optional[int]) -> str:
    """Which way linking copies: "Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes."."""
    r = same_scan_reference(p, gel, other)
    f = other if r == gel else gel
    return f"Gel {p.position_of(f) + 1} takes gel {p.position_of(r) + 1}'s crop, rotation, ladder ticks and lanes."


def set_same_scan_names(p: GelProject, gel: Optional[int], other: Optional[tuple]) -> None:
    """Only the names, no geometry. other: (gel,) links the two (the one that isn't same_scan_reference names the other, and any link the
    gel had before goes); None unlinks it from every gel it is linked with as the same scan."""
    g = _g(gel)
    naming = [k for k in _order(p) if k != g and _named(p, k) == g]
    _set_name(p, g, None)
    for k in naming:
        _set_name(p, k, None)
    if other is None:
        return
    r = same_scan_reference(p, gel, other[0])
    f = other[0] if r == gel else gel
    _set_name(p, _g(f), _image(p, _g(r)))


def other_channel_name(file_name: str) -> Optional[str]:
    """For a LI-COR raw scan's file name (X_700.TIF, x_800.tif, any letter case): the other channel's; None for any other name."""
    path = PurePath(file_name.replace("\\", "/").rsplit("/", 1)[-1])
    stem, ext = path.stem, path.suffix
    if len(stem) <= 4 or stem[-4:] not in ("_700", "_800"):
        return None
    return stem[:-3] + ("800" if stem.endswith("_700") else "700") + ext


def other_channel_gels(p: GelProject, gel: Optional[int]) -> list:
    """The gels whose image is the other LI-COR channel of this gel's file (compared in any letter case), top to bottom."""
    want = other_channel_name(_image(p, _g(gel)))
    if want is None:
        return []
    return [_k(k) for k in _order(p) if k != _g(gel) and _image(p, k).lower() == want.lower()]


def same_scan_problem(pkg, gel: Optional[int], other: Optional[int]) -> Optional[str]:
    """Why a gel can't be linked as the same scan as another: one of them is in colour, or their files' pixel sizes differ; None when
    it can. Numbers in messages count from the top."""
    from .image import SourceImage
    p = pkg.project
    n, m = p.position_of(gel) + 1, p.position_of(other) + 1
    if gel == other:
        return f"gel {n} can't be the same scan as itself."
    a, b = (SourceImage((pkg.image_data if k is None else pkg.strip_data(k)) or b"") for k in (gel, other))
    for s, i in ((a, n), (b, m)):
        if s.channels == 3:
            return f"gel {i} is in color, so it isn't a channel of a scan."
    if (a.width, a.height) != (b.width, b.height):
        return f"gel {n} is {a.width}×{a.height} px and gel {m} is {b.width}×{b.height} px, so they can't be one scan."
    return None


def set_same_scan(pkg, gel: Optional[int], other: Optional[tuple]) -> None:
    """Links a gel as the same scan as another ((gel,)), or unlinks it from the gel it is linked with (None, either way round). The
    reference is same_scan_reference, whichever of the two the gel is. Raises ValueError with same_scan_problem's message, or LinkError
    when a member keeps its original pixels and would have to rotate; nothing changes then."""
    before = pkg.project.copy()
    p = pkg.project.copy()
    if other is None:
        set_same_scan_names(p, gel, None)
        try:
            p = following_links(p, before, gel, pkg.file_size)
        except LinkError:
            pass
    else:
        why = same_scan_problem(pkg, gel, other[0])
        if why is not None:
            raise ValueError(why)
        set_same_scan_names(p, gel, other)
        p = following_links(p, before, gel, pkg.file_size)
    adopt(pkg.project, p)


def link_other_channel(pkg, k: int) -> bool:
    """After gel k was added: when its file is the other LI-COR channel of a gel already in the figure, gray and of the same pixel size,
    links it to that gel as the same scan (the first such gel from the top). A link that can't be made is left out."""
    if not 1 <= k <= len(pkg.project.strips) or pkg.project.strips[k - 1].same_scan_as is not None:
        return False
    from .image import ImageError
    for g in other_channel_gels(pkg.project, k):
        try:
            set_same_scan(pkg, k, (g,))
            return True
        except (ValueError, LinkError, ImageError):   # another size, a colour image, one that can't be read
            continue
    return False
