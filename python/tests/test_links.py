"""Linked gels: an overlay and the two scans it was made from, and two channels of one scan linked without one (`same_scan_as`). They
share their turn, flip, rotation, crop and ladder ticks (stacked, their place too; side by side, their lanes). The same cases as the
Mac tests, with long random runs of edits that must keep the rules. Scans are 120 x 80, 16-bit, with a texture, so a misplaced pixel
shows."""
import json
import random
import shutil
from typing import NamedTuple, Optional

import numpy as np
import pytest

from gelscribe.core import detect, links, ops
from gelscribe.core.image import SourceImage, WorkingImage
from gelscribe.core.links import LinkError, LinkGroup, following_links, link_groups
from gelscribe.core.model import (BandAnnotation, GelProject, GelStrip, Ladder, LadderBand, Lanes, Measurements, OverlaySource,
                                  PixelRect)
from gelscribe.core.package import GelPackage
from gelscribe.core.strips import StackedFigure, StackGeometry, strip_images
from kit import Bench, color_png, gel_png, make_zip, raw_scan, scan16, tick_ys, ticks, tiff, why

RED = scan16(lambda x, y: 6 + (x * 191 + y * 97) % 23400)
GREEN = scan16(lambda x, y: 4 + (x * 13 + y * 7) % 365)
OTHER = scan16(lambda x, y: 100 + (x * 31 + y * 17) % 5000)
W, H = 120, 80
LIST = [250, 130, 100, 70, 55, 35, 25]


def size(_gel):
    return W, H


def package(*names) -> GelPackage:
    """Gels that adjust their pixels: names[0] has the lanes, the others are strips 1, 2, …"""
    data = [RED, GREEN, OTHER]
    pkg = GelPackage.create(data[0], names[0])
    for i, n in enumerate(names[1:], 1):
        pkg.add_strip(data[i % 3], n)
    pkg.project.strict = False
    pkg.project.fill_mode = "white"
    return pkg


def edit(pkg, acting, change):
    """One edit on gel `acting`, with the linked gels following, as the app and the command line make it."""
    before = pkg.project.copy()
    p = pkg.project.copy()
    change(p)
    pkg.project = following_links(p, before, acting, pkg.file_size)


def add_ticks(p, g, rows):
    for y in rows:
        ops.add_tick(p, y, ops.suggested_size(p, y, None, g), True, 1, 60, strip=g)


def tick_list(p, g) -> list:
    return [(b.y, b.size, b.ignore) for b in ticks(p, g)]


def sizes_at(p, g) -> dict:
    return {b.y: b.size for b in ticks(p, g)}


def divider_xs(p, g) -> list:
    return [d.x_top for d in p.lanes_of(g).dividers]


def sides(s) -> list:
    return [s.left, s.top, s.right, s.bottom]


class Linked(NamedTuple):
    pkg: GelPackage
    red: Optional[int]
    green: Optional[int]
    overlay: int
    other: Optional[int]   # the gel that has nothing to do with the overlay

    @property
    def members(self):
        return [self.red, self.green, self.overlay]


def linked_project(setup, side=False, keep=False) -> Linked:
    """A project with a linked overlay. setup: which gel has the lanes, "red", "green" or "other". Every gel adjusts its pixels (so they
    can be rotated) unless `keep`, and has a tick, a band name and a box of its own."""
    r = g = o = None
    if setup == "red":
        pkg = GelPackage.create(RED, "S_700.png")
        g, o = pkg.add_strip(GREEN, "S_800.png"), pkg.add_strip(OTHER, "U.png")
    elif setup == "other":
        pkg = GelPackage.create(OTHER, "U.png")
        r, g = pkg.add_strip(RED, "S_700.png"), pkg.add_strip(GREEN, "S_800.png")
    else:
        pkg = GelPackage.create(GREEN, "S_800.png")
        r, o = pkg.add_strip(RED, "S_700.png"), pkg.add_strip(OTHER, "U.png")
    p = pkg.project
    p.strict = keep
    for s in p.strips:
        s.strict = keep
    p.fill_mode = "white"
    if side:
        ops.set_arrangement(p, "side_by_side")
    ops.set_dividers(p, [30, 60, 90], W, H)
    if side:
        for k in range(1, len(p.strips) + 1):
            ops.set_dividers(p, [40, 80], W, H, gel=k)
    k = pkg.add_overlay(r, g)
    p = pkg.project
    assert p.strips[k - 1].overlay.linked
    for n, gel in enumerate(p.stack_order):
        y = 20 + 7 * n
        ops.add_tick(p, y, None, lane=1, gel_center_x=60, strip=gel)
        ops.add_annotation(p, f"band {n}", y + 13, strip=gel)
        ops.add_box(p, PixelRect(15 + 3 * n, 25, 50, 44), gel, width=W, height=H)
    return Linked(pkg, r, g, k, o)


def quarter(q):
    return lambda m, p, w, h: ops.turn(p, m, q, w, h)


def mirror(left_right):
    return lambda m, p, w, h: ops.flip(p, m, left_right, w, h)


def rotate(m, p, w, h):
    if m:
        ops.set_strip_rotation(p, m, 2.5, w, h)
    else:
        ops.set_rotation(p, 2.5, w, h)


def crop(m, p, w, h):
    if m:
        ops.set_strip_crop(p, m, 11, 7, 101, 66, w, h)
    else:
        p.crop = PixelRect(11, 7, 101, 66).normalized(w, h)
        p.sync_lane_centers(w, h)


def shift(m, p, w, h):
    if m:
        p.strips[m - 1].shift += 6
    else:
        p.main_shift += 6


def stretch(m, p, w, h):
    if m:
        p.strips[m - 1].scale = 1.03


OPS = {"quarter turn": quarter(1), "half turn": quarter(2), "three quarter turn": quarter(3), "flip left right": mirror(True),
       "flip top bottom": mirror(False), "rotate": rotate, "crop": crop, "shift": shift, "stretch": stretch}


def apply(name, m, p):
    """One change to one gel, made as the app and the command line make it."""
    w, h = (H, W) if (p.strips[m - 1].turn if m else p.turn) % 2 else (W, H)
    OPS[name](m, p, w, h)


def marks(p, g) -> list:
    """Gel g's own marks, to compare: its ticks, names, boxes, and its lane dividers and centres."""
    l = p.lanes_of(g)
    return ([("tick", b.y) for b in ticks(p, g)] + [("name", a.text, a.y, a.y2) for a in p.annotations if a.strip == g]
            + [("box", b.rect.x0, b.rect.y0, b.rect.x1, b.rect.y1) for b in p.measure.boxes if b.strip == g]
            + [("divider", d.x_top, d.x_bottom, d.dot_y) for d in l.dividers] + [("centre", c) for c in l.centers])


def state(p, g):
    """What of gel g can change: its geometry as stored, and its marks."""
    if g:
        s = p.strips[g - 1]
        return [s.turn, s.flip, s.rotate_deg, *sides(s), s.shift, s.scale, s.lanes, *marks(p, g)]
    return [p.turn, p.flip, p.rotate_deg, p.crop, p.main_shift, p.lanes, *marks(p, g)]


def geometry(p) -> StackGeometry:
    def working(k):
        return p.strip_project(k).working_size(W, H)
    return StackGeometry(p, *p.working_size(W, H), [working(k + 1) for k in range(len(p.strips))])


SOURCES: dict = {}


def source(data) -> SourceImage:
    if data not in SOURCES:
        SOURCES[data] = SourceImage(data)
    return SOURCES[data]


def expect_lined_up(pkg, members, red, green, overlay, pixels=True):
    """The gels line up: in the figure each takes the same columns and rows of its own image, the same size and place (stacked), and the
    overlay's red and green channels are the red and green gels as the figure shows them. red, green: (gel,), or None when it's gone."""
    p = pkg.project
    g = geometry(p)
    pieces = [g.piece(m) for m in members]
    a = pieces[0]
    for b in pieces[1:]:
        assert (a.source_left, a.source_right, a.source_top, a.source_bottom) == (b.source_left, b.source_right, b.source_top, b.source_bottom)
        assert (a.width, a.height, a.scale) == (b.width, b.height, b.scale)
        if not p.is_side_by_side:
            assert (a.left, a.right, a.shift) == (b.left, b.right, b.shift)
    if not pixels:
        return

    def full(m):   # the whole frame (the crop is the pieces above); a gel that keeps its pixels as it is shown, mapped
        q = (p.strip_project(m) if m else p).copy()
        q.crop = None
        if q.strict:
            q.strict, q.rotate_deg = False, 0
        w = WorkingImage(source(pkg.strip_data(m) if m else pkg.image_data), q)
        return np.asarray(w.figure_image(q)).astype(int), q.effective_rotation
    rgb, _ = full(overlay)
    for channel, gel in ((0, red), (1, green)):
        if gel is not None:
            gray, turned = full(gel[0])
            assert gray.shape == rgb.shape[:2]
            # rotation resamples a gray gel in floating point and a colour one in 16-bit integers: a level or two apart at most
            assert np.abs(gray - rgb[..., channel]).max() <= (0 if turned == 0 else 2)


# ---------------------------------------------------------------------------------------------------- the file


def test_linked_is_written_only_when_on():
    o = OverlaySource("a.png", "b.png", "1", "2", linked=False)
    assert set(o.to_json()) == {"red", "green", "red_sha256", "green_sha256"}
    o.linked = True
    assert o.to_json()["linked"] is True and OverlaySource.from_json(o.to_json()) == o


def test_absent_or_odd_means_unlinked():
    for extra, linked in (({}, False), ({"linked": False}, False), ({"linked": "yes"}, False), ({"linked": 1}, False), ({"linked": True}, True)):
        assert OverlaySource.from_json({"red": "a.png", "green": "b.png", **extra}).linked is linked


def test_a_saved_project_keeps_its_link(tmp_path):
    l = linked_project("red")
    l.pkg.write(tmp_path / "L.gelscribe")
    back = GelPackage.read(tmp_path / "L.gelscribe").project
    assert back == l.pkg.project and link_groups(back) == [LinkGroup(3, [0, 1])]


def test_an_overlay_made_before_links_stays_unlinked_and_nothing_follows():
    l = linked_project("red")
    d = json.loads(l.pkg.project.dumps())
    d.pop("same_scan_as", None)
    for s in d["strips"]:   # as an older version wrote it
        s.pop("same_scan_as", None)
        s.get("overlay", {}).pop("linked", None)
    old = GelProject.from_json(d)
    assert not old.strips[l.overlay - 1].overlay.linked and link_groups(old) == [] and not links.has_linked_overlay(old)
    p = old.copy()
    apply("crop", None, p)
    apply("flip left right", None, p)
    after = following_links(p, old, None, size)
    assert after == p and state(after, l.overlay) == state(old, l.overlay) and state(after, l.green) == state(old, l.green)


def test_add_overlay_links_and_makes_the_green_gel_like_the_red_one():
    pkg = GelPackage.create(RED, "S_700.png")
    pkg.add_strip(GREEN, "S_800.png")
    k = pkg.add_overlay(None, 1)
    assert pkg.project.strips[k - 1].overlay.linked and links.group_of(pkg.project, None) == LinkGroup(2, [0, 1])
    assert links.group_of(pkg.project, 1).overlay == 2 and links.group_of(pkg.project, 2).reference == 0
    adjusted = GelPackage.create(RED, "S_700.png")
    adjusted.add_strip(GREEN, "S_800.png")
    p = adjusted.project
    p.strict, p.fill_mode = False, "white"   # the corners a rotation uncovers: the same white in gray and in colour
    ops.flip(p, None, True, W, H)
    ops.set_rotation(p, 1.5, W, H)
    p.crop = PixelRect(5, 6, 100, 70)
    o = adjusted.add_overlay(None, 1)
    s = adjusted.project.strips[0]
    assert s.flip == "horizontal" and s.rotate_deg == 1.5 and sides(s) == [5, 6, 100, 70]
    expect_lined_up(adjusted, [None, 1, o], (None,), (1,), o)


def test_an_overlay_that_cannot_link_is_made_unlinked():
    pkg = GelPackage.create(RED, "S_700.png")   # red is rotated and green keeps its pixels: linking would leave green unrotated
    pkg.add_strip(GREEN, "S_800.png")
    pkg.project.strict, pkg.project.strips[0].strict = False, True
    ops.set_rotation(pkg.project, 2, W, H)
    before = pkg.project.copy().strips[0]
    k = pkg.add_overlay(None, 1)
    s = pkg.project.strips
    assert not s[k - 1].overlay.linked and s[k - 1].rotate_deg == 2 and s[0] == before


# ---------------------------------------------------------------------------------------------------- shared geometry


@pytest.mark.parametrize("side", [False, True], ids=["stacked", "side by side"])
@pytest.mark.parametrize("setup", ["red", "other", "green"])
def test_every_change_on_every_member_goes_to_all_three(setup, side):
    """All three line up afterwards, each gel's marks moved as that change made to it alone moves them, and the other gel is
    untouched."""
    start = linked_project(setup, side)
    for name in OPS:
        if side and name in ("shift", "stretch"):
            continue
        for acting in start.members:
            if name == "stretch" and acting is None:   # the gel with the lanes isn't stretched
                continue
            before = start.pkg.project.copy()
            p = before.copy()
            apply(name, acting, p)
            p = following_links(p, before, acting, size)
            pkg = GelPackage(p, start.pkg.image_data, start.pkg.strip_images)
            expect_lined_up(pkg, start.members, (start.red,), (start.green,), start.overlay, pixels=acting == start.members[0])
            for m in start.members:
                alone = before.copy()
                if not (name == "stretch" and None in start.members):   # with the gel with the lanes among them, no stretch
                    apply(name, m, alone)
                assert marks(p, m) == marks(alone, m), (name, acting, m)
            assert state(p, start.other) == state(before, start.other), (name, acting)


def step(l, p, acting, change):
    before = p.copy()
    q = p.copy()
    change(q)
    return following_links(q, before, acting, size)


def test_each_shared_part_arrives_exactly():
    l = linked_project("other")
    p = l.pkg.project
    for name in ("half turn", "flip left right", "rotate", "crop", "shift", "stretch"):
        p = step(l, p, l.overlay, lambda q: apply(name, l.overlay, q))
    o = p.strips[l.overlay - 1]
    assert (o.turn, o.flip, o.rotate_deg, o.shift, o.scale) == (2, "horizontal", 2.5, 6, 1.03) and sides(o) == [11, 7, 101, 66]
    for k in (l.red, l.green):
        s = p.strips[k - 1]
        assert (s.turn, s.flip, s.rotate_deg, s.shift, s.scale) == (2, "horizontal", 2.5, 6, 1.03) and sides(s) == sides(o)


def test_a_strips_crop_becomes_the_lanes_gels_crop_and_back():
    l = linked_project("red")
    p = step(l, l.pkg.project, l.overlay, lambda q: ops.set_strip_crop(q, l.overlay, 10.4, 12.6, 70.2, 60.5, W, H))
    assert p.crop == PixelRect(10, 13, 70, 61)   # the columns and rows the strip shows, whole pixels
    assert p.strips[0].left == 10.4 and p.strips[0].bottom == 60.5   # strip to strip: as it is
    expect_lined_up(GelPackage(p, l.pkg.image_data, l.pkg.strip_images), l.members, (None,), (1,), l.overlay)
    p = step(l, p, None, lambda q: setattr(q, "crop", PixelRect(3.5, 4.2, 90.1, 77.9)))
    assert sides(p.strips[0]) == [3, 4, 91, 78]   # a fractional crop is shown rounded out
    expect_lined_up(GelPackage(p, l.pkg.image_data, l.pkg.strip_images), l.members, (None,), (1,), l.overlay)

    def reset(q):
        s = q.strips[l.overlay - 1]
        s.left = s.top = s.right = s.bottom = None
    p = step(l, p, l.overlay, reset)
    assert p.crop is None and sides(p.strips[0]) == [None] * 4


def place(k, by, scale):
    def change(q):
        q.strips[k - 1].shift, q.strips[k - 1].scale = by, scale
    return change


def test_shift_and_stretch_are_shared_only_top_to_bottom():
    l = linked_project("other", side=True)
    before = l.pkg.project
    p = step(l, before, l.overlay, place(l.overlay, 9, 1.2))
    for k in (l.red, l.green):
        assert (p.strips[k - 1].shift, p.strips[k - 1].scale) == (before.strips[k - 1].shift, before.strips[k - 1].scale)
    assert p.strips[l.overlay - 1].shift == 9


def test_back_to_top_to_bottom_the_scans_go_where_the_lanes_gel_is():
    l = linked_project("red")
    p = step(l, l.pkg.project, None, lambda q: setattr(q, "main_shift", 7))
    p = step(l, p, None, lambda q: ops.set_arrangement(q, "side_by_side"))
    p = step(l, p, None, lambda q: setattr(q.strips[l.overlay - 1], "shift", 3))   # side by side its own
    assert p.strips[0].shift == 0 and p.strips[l.overlay - 1].shift == 3
    p = step(l, p, None, lambda q: ops.set_arrangement(q, "top_to_bottom"))
    assert p.main_shift == p.strips[0].shift == p.strips[l.overlay - 1].shift == 7 and p.strips[l.other - 1].shift == 0


def test_with_the_lanes_gel_among_them_the_place_is_whole_pixels_and_unstretched():
    l = linked_project("red")
    p = step(l, l.pkg.project, l.overlay, place(l.overlay, 4.6, 1.05))
    o = p.strips[l.overlay - 1]
    assert (p.main_shift, p.strips[0].shift, p.strips[0].scale, o.shift, o.scale) == (5, 5, 1, 5, 1)
    assert p.lane_alignment(l.overlay)[0] == p.lane_alignment(1)[0] == 0
    assert p.strips[l.other - 1].shift == 0   # the other gel stays where it was


def test_a_member_that_keeps_its_pixels_makes_the_place_whole_pixels():
    l = linked_project("other")
    l.pkg.project.strips[l.green - 1].strict = True
    p = step(l, l.pkg.project, l.overlay, place(l.overlay, 4.4, 1.05))
    assert all((p.strips[k - 1].shift, p.strips[k - 1].scale) == (4, 1) for k in l.members)


def test_when_several_change_the_one_acted_on_wins():
    l = linked_project("other")

    def both(q):
        apply("crop", l.red, q)
        apply("flip top bottom", l.green, q)
    p = step(l, l.pkg.project, l.green, both)
    assert all(p.strips[k - 1].flip == "vertical" and p.strips[k - 1].top is None for k in l.members)
    p = step(l, l.pkg.project, None, both)   # not one of them: the changed one nearest the top (red, gel 2)
    assert all(p.strips[k - 1].flip == "none" and p.strips[k - 1].top == 7 for k in l.members)


# ---------------------------------------------------------------------------------------------------- Keep original pixels


ONE = "Gel {0} keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel {0} first."
MANY = "Gels {} keep their original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for those gels first."


def test_a_rotation_is_refused_and_nothing_changes():
    l = linked_project("red")
    p = l.pkg.project
    p.strict = True   # gel 1, the red one
    before = p.copy()
    assert why(lambda: step(l, p, l.overlay, lambda q: apply("rotate", l.overlay, q)), LinkError) == ONE.format(1)
    assert p == before
    assert links.rotation_problem(p, l.overlay) == ONE.format(1) and links.rotation_problem(p, l.other) is None
    p.strips[0].strict = True
    assert links.rotation_problem(p, None) == MANY.format("1 and 2")
    p.strips[l.overlay - 1].strict = True
    assert links.rotation_problem(p, 1) == MANY.format("1, 2 and 4")
    assert str(LinkError([2, 3])) == MANY.format("2 and 3")


def test_crop_turn_and_flip_still_go_to_all():
    l = linked_project("red", keep=True)
    for name in ("crop", "half turn", "quarter turn", "flip left right"):
        p = step(l, l.pkg.project, l.green, lambda q: apply(name, l.green, q))
        expect_lined_up(GelPackage(p, l.pkg.image_data, l.pkg.strip_images), l.members, (None,), (1,), l.overlay)


def test_turning_it_on_for_a_rotated_member_is_refused():
    pkg = package("S_700.png", "S_800.png")
    add_ticks(pkg.project, None, [20, 60])
    k = pkg.add_overlay(None, 1)
    assert links.strict_problem(pkg.project, 1) is None   # not rotated
    edit(pkg, None, lambda p: ops.set_rotation(p, 5, W, H))
    three = "is linked to gels that are rotated by 5 degrees. Set the rotation to 0 or unlink it first, then keep its original pixels."
    assert links.strict_problem(pkg.project, 1) == "Gel 2 " + three and links.strict_problem(pkg.project, None) == "Gel 1 " + three
    assert links.strict_problem(pkg.project, 9) is None
    before = pkg.project.copy()
    for g in (None, 1, k):
        assert not ops.set_strict(pkg.project, True, W, H, [(W, H), (W, H)], g) and pkg.project == before
    assert ops.set_strict(pkg.project, False, W, H, [(W, H), (W, H)], 1)   # off is never refused
    edit(pkg, None, lambda p: ops.set_rotation(p, 0, W, H))
    assert links.strict_problem(pkg.project, 1) is None
    assert ops.set_strict(pkg.project, True, W, H, [(W, H), (W, H)], 1) and pkg.project.is_strict(1)


def test_the_words_for_a_pair_and_for_several():
    pkg = package("U.png", "S_700.png", "S_800.png")
    edit(pkg, 1, lambda p: ops.set_strip_rotation(p, 1, -1.5, W, H))
    assert links.strict_problem(pkg.project, 2) == ("Gel 3 is linked to a gel that is rotated by -1.5 degrees. Set the rotation to 0 or unlink "
                                                    "it first, then keep its original pixels.")
    assert links.strict_problem(pkg.project, None) is None   # not linked
    for s in pkg.project.strips:   # an older project whose strips follow the lanes gel's setting: that switch would turn it on for both
        s.strict = None
    assert links.strict_problem(pkg.project, None) == ("Gels 2 and 3 are linked and rotated by -1.5 degrees. Set the rotation to 0 or unlink "
                                                       "them first, then keep their original pixels.")
    edit(pkg, 1, lambda p: ops.set_strip_rotation(p, 1, 1, W, H))
    assert "rotated by 1 degree. " in links.strict_problem(pkg.project, 2)
    free = package("A.png", "B.png")   # a rotated gel that isn't linked is free to keep its pixels
    ops.set_rotation(free.project, 3, W, H)
    assert links.strict_problem(free.project, None) is None


@pytest.mark.parametrize("side", [False, True])
def test_while_one_keeps_its_pixels_none_is_stretched(side):
    pkg = package("U.png", "S_700.png", "S_800.png")
    if side:
        ops.set_arrangement(pkg.project, "side_by_side")

    def both(p):
        for s in p.strips:
            s.scale, s.shift = 1.25, 4.4
    edit(pkg, 1, both)
    edit(pkg, 1, lambda p: ops.set_strict(p, True, W, H, [(W, H), (W, H)], 1))
    assert [s.scale for s in pkg.project.strips] == [1, 1]
    if not side:
        assert [s.shift for s in pkg.project.strips] == [4, 4]
    edit(pkg, 2, lambda p: setattr(p.strips[1], "scale", 1.1))   # nor by a later edit
    assert [s.scale for s in pkg.project.strips] == [1, 1]


# ---------------------------------------------------------------------------------------------------- the switch


def test_the_title_and_the_row_notes():
    l = linked_project("other")
    p = l.pkg.project
    assert links.link_title(p, l.overlay) == "Same crop and rotation as gels 2 and 3" and links.link_title(p, 1) is None
    assert links.link_note(p, l.overlay) == "Linked: crop, rotation, turn and flip follow gels 2 and 3"
    assert links.link_note(p, l.red) == "Linked: crop, rotation, turn and flip follow gels 3 and 4" and links.link_note(p, None) is None
    assert links.not_overlay_message(2) == "gel 2 is not an overlay, so it has nothing to link."
    assert links.link_title(linked_project("green").pkg.project, 3) == "Same crop and rotation as gels 2 and 1"   # red, then green


def link(k, on):
    return lambda p: setattr(p.strips[k - 1].overlay, "linked", on)


def test_off_lets_the_overlay_go_its_way_and_on_makes_it_like_red():
    l = linked_project("red")
    pkg = l.pkg
    link(l.overlay, False)(pkg.project)
    before = pkg.project.copy()

    def work(p):
        for name in ("half turn", "flip top bottom", "rotate", "crop", "shift"):
            apply(name, None, p)
    edit(pkg, None, work)
    p = pkg.project
    assert state(p, l.overlay) == state(before, l.overlay)
    # green, still linked to red as the other channel of its scan, goes along
    assert link_groups(p) == [LinkGroup(None, [0], [l.green])]
    alone = before.copy()
    for name in ("half turn", "flip top bottom", "rotate"):
        apply(name, 1, alone)
    assert marks(p, 1) == marks(alone, 1)
    unlinked = p.copy()
    edit(pkg, l.overlay, link(l.overlay, True))   # on: like red, its names and boxes going along, with red's ladder ticks
    p = pkg.project
    expect_lined_up(pkg, l.members, (None,), (1,), l.overlay)
    alone = unlinked.copy()
    for name in ("half turn", "flip top bottom", "rotate"):
        apply(name, l.overlay, alone)
    assert [m for m in marks(p, l.overlay) if m[0] != "tick"] == [m for m in marks(alone, l.overlay) if m[0] != "tick"]
    assert tick_ys(p, l.overlay) == tick_ys(p, None) and len(tick_ys(p, None)) == 1
    assert p.strips[0].shift == p.main_shift == 6 and state(p, None) == state(unlinked, None)   # the reference itself doesn't move


def test_with_red_gone_green_is_the_reference():
    l = linked_project("other")
    pkg = l.pkg
    link(l.overlay, False)(pkg.project)
    pkg.remove_strip(l.red)   # gel 2 out: green is strip 1, the overlay strip 2
    p = pkg.project
    ops.flip(p, 1, True, W, H)
    ops.set_strip_crop(p, 1, 4, 5, 90, 70, W, H)
    assert links.link_title(p, 2) == "Same crop and rotation as gel 2"
    unlinked = p.copy()
    edit(pkg, 2, link(2, True))
    p = pkg.project
    assert link_groups(p) == [LinkGroup(2, [1])] and p.strips[1].flip == "horizontal" and sides(p.strips[1]) == [4, 5, 90, 70]
    assert p.strips[0] == unlinked.strips[0]
    ops.remove_strip(p, 1)   # and both gone: no switch, no group
    assert links.link_title(p, 1) is None and link_groups(p) == [] and links.link_note(p, 1) is None


def test_turning_it_on_is_refused_when_it_would_rotate_a_gel_that_keeps_its_pixels():
    l = linked_project("red")
    p = l.pkg.project
    link(l.overlay, False)(p)
    ops.set_rotation(p, 3, W, H)
    p.strips[0].strict = True   # green, gel 2
    assert why(lambda: step(l, p, l.overlay, link(l.overlay, True)), LinkError) == ONE.format(2)
    # a reference that keeps its own pixels shows no rotation: the others take none, and its stored angle goes to 0 with them
    p.strips[0].strict, p.strict = False, True
    q = step(l, p, l.overlay, link(l.overlay, True))
    assert q.rotate_deg == q.strips[0].rotate_deg == q.strips[l.overlay - 1].rotate_deg == 0 and marks(q, None) == marks(p, None)


# ---------------------------------------------------------------------------------------------------- who is linked


def test_a_removed_member_leaves_a_working_pair():
    l = linked_project("other")
    l.pkg.remove_strip(l.green)   # the overlay is strip 2 now, red strip 1
    start = l.pkg.project
    assert link_groups(start) == [LinkGroup(2, [1])] and links.link_note(start, 1) == "Linked: crop, rotation, turn and flip follow gel 3"
    for name in ("quarter turn", "flip left right", "rotate", "crop", "shift", "stretch"):
        p = step(l, start, 2, lambda q: apply(name, 2, q))
        expect_lined_up(GelPackage(p, l.pkg.image_data, l.pkg.strip_images), [1, 2], (1,), None, 2)
        assert state(p, None) == state(start, None)


def test_a_gel_is_in_one_group_the_first_overlays_and_names_match_as_the_disk_does():
    pkg = GelPackage.create(RED, "S_700.png")
    pkg.add_strip(GREEN, "S_800.png")
    pkg.add_overlay(None, 1)
    pkg.add_overlay(1, None)
    p = pkg.project
    assert p.strips[2].overlay.linked and link_groups(p) == [LinkGroup(2, [0, 1])]
    assert links.link_title(p, 3) is None and links.link_note(p, 3) is None
    q = p.copy()
    q.strips[1].overlay.linked = False   # the first one unlinked: the second has them
    assert link_groups(q) == [LinkGroup(3, [1, 0])]
    q = p.copy()
    q.strips[1].overlay.red = "s_700.PNG"   # a name in other capitals is the same file
    assert link_groups(q) == [LinkGroup(2, [0, 1])]


def test_a_project_without_a_link_is_left_alone():
    pkg = package("A.png", "B.png")
    before = pkg.project.copy()
    apply("flip left right", None, pkg.project)
    assert following_links(pkg.project, before, None, lambda g: None) is pkg.project


def test_the_other_overlay_stays_as_it_is_unlinked_when_the_first_goes():
    pkg = package("S_700.png", "S_800.png")
    edit(pkg, None, lambda p: add_ticks(p, None, [20, 40]))
    first, second = pkg.add_overlay(None, 1), pkg.add_overlay(1, None)
    edit(pkg, None, lambda p: ops.set_rotation(p, 3, W, H))
    assert pkg.project.strips[second - 1].rotate_deg == 0
    pkg.remove_strip(first)
    k = second - 1
    left = pkg.project.strips[k - 1]
    assert not left.overlay.linked and left.rotate_deg == 0 and link_groups(pkg.project) == [LinkGroup(None, [0], [1])]
    edit(pkg, k, link(k, True))
    assert pkg.project.strips[k - 1].rotate_deg == 3 and tick_list(pkg.project, k) == tick_list(pkg.project, None)


def test_a_new_overlay_with_another_gel_in_red_keeps_the_lanes_gels_work():
    pkg = package("A.png", "B.png")
    p = pkg.project
    ops.turn(p, None, 1, W, H)
    ops.set_dividers(p, [20, 40, 60], H, W)
    add_ticks(p, None, [30, 60, 90])
    ops.add_annotation(p, "name", 50)
    p.crop = PixelRect(4, 6, 70, 110)
    before = p.copy()
    k = pkg.add_overlay(1, None)
    p = pkg.project
    assert p.turn == 1 and p.crop == before.crop and p.lanes == before.lanes and tick_list(p, None) == tick_list(before, None)
    assert p.annotations == before.annotations and links.group_of(p, k).reference == 0
    assert (p.strips[k - 1].overlay.red, p.strips[k - 1].overlay.green) == ("B.png", "A.png")   # the colours as chosen
    for g in (1, k):
        s = p.strips[g - 1]
        assert s.turn == 1 and sides(s) == [4, 6, 70, 110] and tick_list(p, g) == tick_list(p, None)
    edit(pkg, k, link(k, False))   # and relinking after the lanes gel was worked on
    edit(pkg, None, lambda q: ops.set_rotation(q, 3, H, W))
    worked = pkg.project.copy()
    edit(pkg, k, link(k, True))
    p = pkg.project
    assert p.rotate_deg == 3 and p.lanes == worked.lanes and tick_list(p, None) == tick_list(worked, None)
    assert [s.rotate_deg for s in p.strips] == [3, 3] and tick_list(p, k) == tick_list(p, None)


# ---------------------------------------------------------------------------------------------------- one ladder


def test_sizes_start_from_the_top_whichever_gel_is_acted_on():
    for order in ([0, 1, 2], [1, 0, 2], [2, 1, 0], [1, 2, 0]):
        for acting in (None, 1, 2):
            pkg = package("S_700.png", "S_800.png")
            pkg.add_overlay(None, 1)
            ops.reorder(pkg.project, order)
            pkg.project.ladder = Ladder(lane=1, sizes=list(LIST))
            edit(pkg, acting, lambda p: add_ticks(p, acting, [20, 40, 60]))
            for g in (None, 1, 2):
                assert sizes_at(pkg.project, g) == {20: 250, 40: 130, 60: 100}, (order, acting, g)
            edit(pkg, acting, lambda p: p.assign_ladder(LIST))
            for g in (None, 1, 2):
                assert sizes_at(pkg.project, g) == {20: 250, 40: 130, 60: 100}, (order, acting, g)
            assert pkg.project.ladder_warnings == []


def test_under_another_gel_the_linked_gels_still_start_from_the_top():
    pkg = package("U.png", "S_700.png", "S_800.png")
    pkg.project.ladder = Ladder(lane=1, sizes=list(LIST))
    edit(pkg, None, lambda p: add_ticks(p, None, [15, 30]))
    edit(pkg, 2, lambda p: add_ticks(p, 2, [20, 40]))
    edit(pkg, 2, lambda p: p.assign_ladder(LIST))
    assert sizes_at(pkg.project, 1) == sizes_at(pkg.project, 2) == {20: 250, 40: 130} and sizes_at(pkg.project, None) == {15: 250, 30: 130}


@pytest.mark.parametrize("side", [False, True])
def test_a_new_overlay_takes_the_scans_ticks_and_lanes(side):
    pkg = package("S_700.png", "S_800.png")
    if side:
        ops.set_arrangement(pkg.project, "side_by_side")
    pkg.project.ladder = Ladder(lane=1, sizes=list(LIST))

    def work(p):
        ops.set_dividers(p, [30, 60, 90], W, H)
        add_ticks(p, None, [20, 40, 60])
    edit(pkg, None, work)
    k = pkg.add_overlay(None, 1)
    assert tick_list(pkg.project, k) == tick_list(pkg.project, None) and len(tick_list(pkg.project, k)) == 3
    if side:
        assert pkg.project.lanes_of(k) == pkg.project.lanes and divider_xs(pkg.project, k) == [30, 60, 90]
    edit(pkg, k, lambda p: add_ticks(p, k, [70]))   # one more tick on the overlay keeps the others
    for g in (None, 1, k):
        assert sizes_at(pkg.project, g) == {20: 250, 40: 130, 60: 100, 70: 70}


def test_overlays_of_gels_with_other_ticks():
    pkg = package("A.png", "B.png")   # the lanes gel without ticks, the other scan with some: the others take those
    add_ticks(pkg.project, 1, [25, 50])
    k = pkg.add_overlay(None, 1)
    assert len(tick_list(pkg.project, k)) == 2 and tick_list(pkg.project, None) == tick_list(pkg.project, 1)
    pkg = package("A.png", "B.png")   # one that can't be linked still takes the red gel's ticks
    add_ticks(pkg.project, None, [25, 50])
    ops.set_rotation(pkg.project, 2, W, H)
    pkg.project.strips[0].strict = True
    k = pkg.add_overlay(None, 1)
    assert not pkg.project.strips[k - 1].overlay.linked
    assert tick_list(pkg.project, k) == tick_list(pkg.project, None) and tick_list(pkg.project, 1) == []


def moved(g, a, b):
    def change(p):
        next(t for t in p.ladder.bands if t.strip == g and t.y == a).y = b
    return change


def test_the_first_tick_on_a_member_without_ticks_keeps_the_others():
    """A project saved before overlays took their scans' ticks: the overlay is linked and has none."""
    pkg = package("S_700.png", "S_800.png")
    pkg.project.ladder = Ladder(lane=1, sizes=list(LIST))
    k = pkg.add_overlay(None, 1)
    for g in (None, 1):
        add_ticks(pkg.project, g, [20, 40, 60])
    edit(pkg, k, lambda p: add_ticks(p, k, [50]))
    assert all(tick_ys(pkg.project, g) == [20, 40, 50, 60] for g in (None, 1, k))
    assert sizes_at(pkg.project, k)[50] == 100   # a guess by its place among all of them
    other = package("S_700.png", "S_800.png")   # and the other way: an edit of a gel that has ticks fills the one without
    o = other.add_overlay(None, 1)
    for g in (None, 1):
        add_ticks(other.project, g, [20, 40])
    edit(other, None, moved(None, 40, 44))
    assert all(tick_ys(other.project, g) == [20, 44] for g in (None, 1, o))


def test_an_edit_of_one_tick_changes_that_tick_not_the_set():
    pkg = package("S_700.png", "S_800.png")   # members whose ticks differ (an older file)
    add_ticks(pkg.project, None, [20, 40])
    add_ticks(pkg.project, 1, [20, 40, 66])
    edit(pkg, None, moved(None, 40, 43))
    assert tick_ys(pkg.project, 1) == [20, 43, 66]

    def drop(p):
        p.ladder.bands = [b for b in p.ladder.bands if not (b.strip is None and b.y == 20)]
    edit(pkg, None, drop)
    assert tick_ys(pkg.project, 1) == [43, 66] and tick_ys(pkg.project, None) == [43]
    edit(pkg, None, lambda p: add_ticks(p, None, [30]))
    assert tick_ys(pkg.project, 1) == [30, 43, 66]


def test_a_turn_and_new_ticks_in_one_edit_both_arrive():
    pkg = package("S_700.png", "S_800.png")
    edit(pkg, None, lambda p: add_ticks(p, None, [20, 40]))

    def both(p):
        ops.flip(p, 1, False, W, H)
        add_ticks(p, 1, [10])
    edit(pkg, 1, both)
    assert pkg.project.flip == "vertical" and tick_ys(pkg.project, None) == [10, 39, 59]
    assert tick_list(pkg.project, None) == tick_list(pkg.project, 1)


def test_relinking_an_overlay_gives_it_the_references_ticks_but_keeps_its_names():
    pkg = package("S_700.png", "S_800.png")
    edit(pkg, None, lambda p: add_ticks(p, None, [20, 40]))
    k = pkg.add_overlay(None, 1)
    edit(pkg, k, link(k, False))

    def own(p):
        p.ladder.bands = [b for b in p.ladder.bands if b.strip != k]
        p.annotations.append(BandAnnotation(33, "own", strip=k))
    edit(pkg, k, own)
    assert len(ticks(pkg.project, None)) == 2 and ticks(pkg.project, k) == []
    edit(pkg, k, link(k, True))
    assert tick_list(pkg.project, k) == tick_list(pkg.project, None) and len(ticks(pkg.project, k)) == 2
    assert [a.text for a in pkg.project.annotations] == ["own"]


def test_only_the_gels_it_concerns_get_new_sizes():
    p = GelProject(image="a.png")
    p.strips = [GelStrip(n) for n in ("b.png", "c.png", "d.png")]
    # gel 1's faint 70 was skipped by Find Bands; gel 2 carries on after 55; gel 3 has its own ladder with a skip of its own
    p.strips[1].own_ladder = True
    p.ladder = Ladder(lane=1, sizes=list(LIST), bands=[
        LadderBand(10, 250), LadderBand(20, 130), LadderBand(30, 100), LadderBand(50, 55), LadderBand(10, 35, strip=1), LadderBand(20, 25, strip=1),
        LadderBand(10, 250, strip=2), LadderBand(20, 100, strip=2), LadderBand(30, 70, strip=3)])

    def sizes(g):
        return [b.size for b in ticks(p, g)]
    ops.set_own_ladder(p, 1, True)
    assert sizes(1) == [250, 130] and sizes(None) == [250, 130, 100, 55] and sizes(2) == [250, 100] and sizes(3) == [70]
    ops.set_own_ladder(p, 1, False)   # carries on after gel 1's last size again, not after a count of four
    assert sizes(1) == [35, 25] and sizes(None) == [250, 130, 100, 55] and sizes(2) == [250, 100] and sizes(3) == [70]
    ops.set_own_ladder(p, 3, True)
    assert sizes(3) == [250] and sizes(2) == [250, 100]
    ops.set_own_ladder(p, 2, False)
    assert sizes(2) == [None, None] and sizes(3) == [250] and sizes(1) == [35, 25] and sizes(None) == [250, 130, 100, 55]


# ---------------------------------------------------------------------------------------------------- one set of lanes, side by side


def test_switching_to_side_by_side_gives_every_member_the_references_lanes():
    pkg = package("S_700.png", "S_800.png")
    k = pkg.add_overlay(None, 1)
    edit(pkg, None, lambda p: ops.set_dividers(p, [30, 60, 90], W, H))
    pkg.project.strips[0].lanes = Lanes(centers=[11], width=9)   # left from an earlier time side by side
    edit(pkg, 1, lambda p: ops.set_arrangement(p, "side_by_side"))
    assert all(pkg.project.lanes_of(g) == pkg.project.lanes for g in (1, k)) and pkg.project.lane_count == 12
    edit(pkg, 1, lambda p: ops.add_divider(p, 105, 20, W, H, 1))   # a divider on gel 2 adds to the ones there are
    assert all(divider_xs(pkg.project, g) == [30, 60, 90, 105] for g in (None, 1, k))


def test_a_member_without_lanes_never_takes_the_others_lanes_away():
    pkg = package("S_700.png", "S_800.png")
    pkg.project.arrangement = "side_by_side"   # an older file: linked, gel 2 without lanes
    ops.set_dividers(pkg.project, [30, 60, 90], W, H)
    pkg.project.strips[0].lanes = None
    edit(pkg, 1, lambda p: ops.add_divider(p, 105, 20, W, H, 1))
    for g in (None, 1):
        assert divider_xs(pkg.project, g) == [30, 60, 90, 105] and len(pkg.project.lanes_of(g).centers) == 5


def test_a_strips_own_dividers_turn_with_its_picture():
    pkg = package("A.png", "B.png")   # not linked: the same scan twice, rotated the same, has the same marks
    p = pkg.project
    ops.set_arrangement(p, "side_by_side")
    for g in (None, 1):
        ops.set_dividers(p, [25, 50, 75], W, H, g)
        add_ticks(p, g, [20, 60])
    ops.set_rotation(p, 5, W, H)
    assert p.lanes_of(1).dividers[0].x_top == 25   # the other gel stays
    ops.set_strip_rotation(p, 1, 5, W, H)
    assert p.lanes_of(1) == p.lanes and p.lanes.dividers[0].x_top != 25
    assert tick_ys(p, 1) == tick_ys(p, None)
    ops.set_strip_rotation(p, 1, 0, W, H)
    assert abs(p.lanes_of(1).dividers[0].x_top - 25) < 1e-6


def test_linked_gels_keep_the_same_lanes_through_every_turn():
    for name in ("rotate", "half turn", "flip left right", "flip top bottom", "crop", "quarter turn"):
        for acting in (None, 1):
            pkg = package("S_700.png", "S_800.png")

            def start(p):
                ops.set_arrangement(p, "side_by_side")
                ops.set_dividers(p, [30, 60, 90], W, H)
                p.lanes.dividers[0].x_bottom = 36   # one that leans
            edit(pkg, None, start)
            edit(pkg, None, lambda p: add_ticks(p, None, [20, 60]))
            edit(pkg, acting, lambda p: apply(name, acting, p))
            assert pkg.project.lanes_of(1) == pkg.project.lanes, (name, acting)
            assert tick_list(pkg.project, 1) == tick_list(pkg.project, None), (name, acting)


# ---------------------------------------------------------------------------------------------------- marks in many small turns


def big(side, linked, dividers=True) -> GelProject:
    """A 1200 x 900 gel and a strip of that size with ticks and names near the top, middle and bottom. Only the numbers count."""
    p = GelProject(image="S.png", strict=False, strips=[GelStrip("T.png", strict=False)])
    if linked:
        p.strips[0].same_scan_as = "S.png"
    if side:
        p.arrangement = "side_by_side"
    for g in ((None, 1) if side else (None,)):
        if dividers:
            ops.set_dividers(p, [300, 500, 700, 900], 1200, 900, g)
        else:
            p.set_lanes_of(Lanes(centers=[200, 400, 600, 800, 1000], width=150), g)
    p.ladder = Ladder(lane=1)
    for g in (None, 1):
        for y in (60.0, 450.0, 850.0):
            p.ladder.bands.append(LadderBand(y, strip=g))
            p.annotations.append(BandAnnotation(y, "n", y2=y + 20, marker="bracket", side="left" if y == 450 else "right", strip=g))
    return p


def turned(p, g, steps, degrees):
    """Gel g rotated to degrees, 2 x degrees, …, each step an edit that linked gels follow."""
    q = p.copy()
    for i in range(1, steps + 1):
        before = q.copy()
        if g:
            ops.set_strip_rotation(q, g, degrees * i, 1200, 900)
        else:
            ops.set_rotation(q, degrees * i, 1200, 900)
        q = following_links(q, before, g, lambda _: (1200, 900))
    return q


def rows(p, g) -> list:
    return tick_ys(p, g) + [y for a in p.annotations if a.strip == g for y in (a.y, a.y2)]


def furthest(a, b) -> float:
    return max(abs(x - y) for x, y in zip(a, b))


@pytest.mark.parametrize("g", [None, 1])
@pytest.mark.parametrize("side", [False, True])
def test_thirty_steps_of_a_tenth_end_where_one_of_three_degrees_does(side, g):
    for linked in (False, True):
        p = big(side, linked)
        small = turned(p, g, 30, 0.1)
        many = rows(small, g)
        assert len(many) == 9 and many != rows(p, g) and furthest(many, rows(turned(p, g, 1, 3), g)) < 0.01
        back = turned(small, g, 1, 0)   # and back to 0, where they were
        assert furthest(rows(back, g), rows(p, g)) < 0.01
        if linked:
            assert rows(small, None) == rows(small, 1) and rows(back, None) == rows(back, 1)
    p = big(side, False, dividers=False)   # lanes with only centres
    assert furthest(rows(turned(p, g, 30, 0.1), g), rows(turned(p, g, 1, 3), g)) < 0.01
    # a tick turns with the band it is on: lane 1's centre is 200, the gel's centre 599.5, 449.5
    t = np.radians(3)
    want = -np.sin(t) * (200 - 599.5) + np.cos(t) * (60 - 449.5) + 449.5
    assert abs(rows(turned(big(True, False), g, 30, 0.1), g)[0] - want) < 0.01


# ---------------------------------------------------------------------------------------------------- long random runs


def broken(p) -> list:
    """Every rule at once, after each edit: what is wrong."""
    out = []
    stack = geometry(p)

    def turn(g):
        return (p.strips[g - 1].turn, p.strips[g - 1].flip) if g else (p.turn, p.flip)

    def angle(g):
        return 0 if p.is_strict(g) else p.strips[g - 1].rotate_deg if g else p.rotate_deg

    def kept(g):
        q = stack.piece(g)
        return q and [round(v, 6) for v in (q.source_left, q.source_right, q.source_top, q.source_bottom)]

    def lanes(g):
        l = p.lanes_of(g)
        return [(d.x_top, d.x_bottom, d.dot_y) for d in l.dividers] + l.centers

    def where(g):
        q = stack.piece(g)
        return q and (q.left, q.right, q.scale)
    for group in link_groups(p):
        members = [m or None for m in group.members]
        for what, f in (("turn", turn), ("rotation", angle), ("rows and columns", kept), ("ticks", lambda g: tick_list(p, g)),
                        ("lanes", lanes) if p.is_side_by_side else ("place", where)):
            values = [f(m) for m in members]
            if any(v != values[0] for v in values):
                out.append(f"{what}: {values}")
        if any(p.is_strict(m) for m in members) and any(m and p.strips[m - 1].scale != 1 for m in members):
            out.append("stretched with one kept")
    return out


@pytest.mark.parametrize("part", range(4))
def test_the_rules_hold_through_long_random_runs(part):
    starts = [package("S_700.png", "S_800.png", "U.png"), package("U.png", "S_700.png", "S_800.png"), package("A.png", "B.png", "S_800.png")]
    for seed in range(part * 15 + 1, part * 15 + 16):
        r = random.Random(seed)
        pkg = GelPackage(starts[seed % 3].project.copy(), starts[seed % 3].image_data, dict(starts[seed % 3].strip_images))
        pkg.project.ladder = Ladder(lane=1, sizes=list(LIST))
        ops.set_dividers(pkg.project, [30, 60, 90], W, H)
        log = []
        for _ in range(25):
            before = pkg.project.copy()
            g, other = r.choice(before.stack_order), r.choice(before.stack_order)
            w, h = (H, W) if (before.strips[g - 1].turn if g else before.turn) % 2 else (W, H)
            overlays = [i + 1 for i, s in enumerate(before.strips) if s.overlay is not None]
            op, y, x = r.randrange(20), r.randrange(3, h - 3), r.randrange(3, w - 3)
            tick = r.choice(ticks(before, g)) if ticks(before, g) else None
            log.append((op, g, other, x, y))

            def same(p):
                return next(b for b in p.ladder.bands if b.uid == tick.uid)
            try:
                if op == 0:
                    edit(pkg, g, lambda p: apply(list(OPS)[x % 5], g, p))   # turns and flips
                elif op in (1, 2):
                    if links.rotation_problem(before, g) is None:
                        d = [0, 2, -3.5, 5][x % 4]
                        edit(pkg, g, lambda p: ops.set_strip_rotation(p, g, d, w, h) if g else ops.set_rotation(p, d, w, h))
                elif op in (3, 4):
                    def cropped(p):
                        l, t = min(x, w - 20), min(y, h - 20)
                        if g:
                            ops.set_strip_crop(p, g, l, t, l + 18, t + 19, w, h)
                        else:
                            p.crop = PixelRect(l, t, l + 18, t + 19)
                            p.sync_lane_centers(w, h)
                    edit(pkg, g, cropped)
                elif op == 5:
                    if g:
                        edit(pkg, g, lambda p: setattr(p.strips[g - 1], "shift", x - 40.5))
                    elif not before.is_side_by_side:
                        edit(pkg, g, lambda p: setattr(p, "main_shift", x - 40))
                elif op == 6:
                    if g and not before.is_strict(g):
                        edit(pkg, g, lambda p: setattr(p.strips[g - 1], "scale", 1 + y / 200))
                elif op == 7:
                    edit(pkg, g, lambda p: ops.set_arrangement(p, "top_to_bottom" if before.is_side_by_side else "side_by_side"))
                elif op in (8, 9):
                    edit(pkg, g, lambda p: add_ticks(p, g, [y]))
                elif op == 10 and tick:
                    edit(pkg, g, lambda p: setattr(same(p), "y", y))
                elif op == 11 and tick:
                    edit(pkg, g, lambda p: p.ladder.bands.remove(same(p)))
                    group = links.group_of(before, g)
                    for m in (group.members if group else [g]):
                        assert len(ticks(pkg.project, m or None)) == len(ticks(before, m or None)) - 1, (seed, log)
                elif op == 12:
                    edit(pkg, g, lambda p: p.assign_ladder(LIST))
                elif op == 13:
                    edit(pkg, g, lambda p: ops.add_divider(p, x, y, w, h, g if before.is_side_by_side else None))
                elif op == 14 and overlays:
                    o = r.choice(overlays)
                    edit(pkg, o, link(o, not before.strips[o - 1].overlay.linked))
                elif op == 15 and g != other:
                    links.set_same_scan(pkg, g, (other,))
                elif op == 16:
                    links.set_same_scan(pkg, g, None)
                elif op == 17:
                    if g and len(before.strips) > 1:
                        pkg.remove_strip(g)
                    elif len(before.strips) < 5 and g != other:
                        pkg.add_overlay(g, other)
                elif op == 18:
                    on, done = not before.is_strict(g), []
                    each = [before.strip_project(k + 1).working_size(W, H) for k in range(len(before.strips))]
                    edit(pkg, g, lambda p: done.append(ops.set_strict(p, on, *before.working_size(W, H), each, g)))
                    assert done == [not on or links.strict_problem(before, g) is None], (seed, log)
                elif op == 19:
                    edit(pkg, g, lambda p: ops.reorder(p, r.sample(range(len(p.stack_order)), len(p.stack_order))))
            except AssertionError:
                raise
            except Exception:
                assert pkg.project == before, f"seed {seed}: a refused change left something behind\n{log}"
            p = pkg.project
            if op in (14, 15) or (op == 17 and len(p.strips) > len(before.strips)):   # linking never costs the lanes gel its work
                if ticks(before, None):
                    assert tick_list(p, None) == tick_list(before, None), (seed, log)
                if before.lanes.dividers:
                    assert p.lanes.dividers == before.lanes.dividers, (seed, log)
                assert (p.turn, p.flip, p.crop) == (before.turn, before.flip, before.crop), (seed, log)
            assert broken(p) == [], f"seed {seed}\n" + "\n".join(map(str, log))


# ---------------------------------------------------------------------------------------------------- two channels of one scan


def pair() -> GelPackage:
    """A.png (the gel with the lanes: adjusted, cropped, rotated, five lanes, two sized ticks, a name) and B.png (gel 2, the same size),
    not linked: their names don't say they are channels of a scan."""
    pkg = GelPackage.create(RED, "A.png")
    p = pkg.project
    p.strict, p.fill_mode = False, "white"
    ops.set_dividers(p, [24, 44, 64, 84], W, H)
    p.crop = PixelRect(4, 6, 110, 74)
    ops.set_rotation(p, 1.5, W, H)
    ops.add_tick(p, 20, 250, lane=1, gel_center_x=60)
    ops.add_tick(p, 50, 100, lane=1, gel_center_x=60)
    ops.add_annotation(p, "band", 40)
    pkg.add_strip(GREEN, "B.png")
    assert p.strips[0].same_scan_as is None and not links.has_links(p)
    return pkg


def full_ticks(p, g):
    return [(b.y, b.size, b.auto, b.ignore) for b in ticks(p, g)]


def test_the_key_is_written_only_when_set_and_read_leniently():
    p = GelProject(image="A.png", strips=[GelStrip("B.png")])
    assert "same_scan_as" not in p.dumps() and GelProject.loads(p.dumps()).strips[0].same_scan_as is None
    p.strips[0].same_scan_as, p.same_scan_as = "A.png", "B.png"
    d = json.loads(p.dumps())
    assert d["same_scan_as"] == "B.png" and d["strips"][0]["same_scan_as"] == "A.png" and GelProject.loads(p.dumps()) == p
    q = GelProject.from_json({"image": "A.png", "same_scan_as": 5, "strips": [{"image": "B.png", "same_scan_as": ""}]})
    assert q.same_scan_as is None and q.strips[0].same_scan_as is None and not links.has_links(q) and link_groups(q) == []
    q.strips[0].same_scan_as = "gone.png"   # a name that is no gel of the project links nothing
    assert links.has_links(q) and link_groups(q) == [] and links.group_of(q, 1) is None


def test_linking_makes_the_gel_like_the_other_ticks_included():
    pkg = pair()
    links.set_same_scan(pkg, 1, (None,))
    p = pkg.project
    s = p.strips[0]
    assert s.same_scan_as == "A.png" and p.same_scan_as is None and link_groups(p) == [LinkGroup(None, [0], [1])]
    assert s.rotate_deg == 1.5 and sides(s) == [4, 6, 110, 74]
    assert full_ticks(p, 1) == full_ticks(p, None) and len(ticks(p, 1)) == 2   # sizes and guesses too
    assert s.own_ladder and p.ladder_warnings == []   # a ladder of their own: no "the same size on more than one tick"
    assert not [a for a in p.annotations if a.strip == 1]   # names stay each gel's own
    assert links.link_note(p, 1) == "Linked: crop, rotation, ladder ticks and lanes follow gel 1"
    assert links.link_note(p, None) == "Linked: crop, rotation, ladder ticks and lanes follow gel 2"
    assert links.same_scan_title(p, None) == "Same scan as gel 1: share crop, rotation, ladder ticks and lanes"
    links.set_same_scan(pkg, 1, None)   # off: each gel keeps what it has and goes its own way
    assert pkg.project.strips[0].same_scan_as is None and not links.has_links(pkg.project)
    edit(pkg, None, lambda q: ops.add_tick(q, 30, 150, lane=1, gel_center_x=60))
    assert len(ticks(pkg.project, None)) == 3 and len(ticks(pkg.project, 1)) == 2


def test_turned_on_from_the_gel_with_the_lanes_it_keeps_its_work_and_gives_it():
    pkg = pair()
    before = pkg.project.copy()
    takes = "Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes."
    assert links.same_scan_copy_note(before, None, 1) == links.same_scan_copy_note(before, 1, None) == takes
    links.set_same_scan(pkg, None, (1,))
    p = pkg.project
    s = p.strips[0]
    assert p.same_scan_as is None and s.same_scan_as == "A.png" and p.crop == before.crop and p.rotate_deg == 1.5
    assert full_ticks(p, None) == full_ticks(before, None) == full_ticks(p, 1) and s.rotate_deg == 1.5 and sides(s) == [4, 6, 110, 74]
    assert links.same_scan_linked(p, None) == (1,) and links.same_scan_linked(p, 1) == (None,)
    links.set_same_scan(pkg, None, None)   # off from the gel that doesn't hold the name
    assert pkg.project.strips[0].same_scan_as is None and not links.has_links(pkg.project)
    # two stacked gels: the higher one is the reference, whichever the link is made from
    pkg.add_strip(GREEN, "C.png")
    pkg.project.strips[0].top, pkg.project.strips[0].bottom = 10, 60
    assert links.same_scan_copy_note(pkg.project, 2, 1) == "Gel 3 takes gel 2's crop, rotation, ladder ticks and lanes."
    links.set_same_scan(pkg, 1, (2,))
    a, c = pkg.project.strips
    assert c.same_scan_as == "B.png" and a.same_scan_as is None and a.top == c.top == 10 and c.bottom == 60


def test_every_shared_edit_goes_both_ways():
    pkg = pair()
    links.set_same_scan(pkg, 1, (None,))

    def both():
        a = full_ticks(pkg.project, None)
        assert a == full_ticks(pkg.project, 1)
        return a
    edit(pkg, 1, lambda p: ops.add_tick(p, 35, None, lane=1, gel_center_x=60, strip=1))
    assert 35 in [t[0] for t in both()]
    edit(pkg, None, moved(None, 35, 38))
    assert 38 in [t[0] for t in both()] and 35 not in [t[0] for t in both()]

    def sized(p):
        a, b = (next(t for t in p.ladder.bands if t.strip == 1 and t.y == y) for y in (38, 50))
        a.size, a.auto, b.ignore, b.size = 150, False, True, None
    edit(pkg, 1, sized)
    assert (38, 150, False, False) in both() and (50, None, False, True) in both()

    def deleted(p):
        p.ladder.bands = [b for b in p.ladder.bands if not (b.strip is None and b.y == 38)]
    edit(pkg, None, deleted)
    assert 38 not in [t[0] for t in both()]

    def rows_cut(p):
        p.strips[0].top, p.strips[0].bottom = 10, 70
    edit(pkg, 1, rows_cut)
    assert (pkg.project.crop.y0, pkg.project.crop.y1) == (10, 70)
    edit(pkg, None, lambda p: ops.set_rotation(p, -2, W, H))
    assert pkg.project.strips[0].rotate_deg == -2 and both()
    edit(pkg, 1, lambda p: ops.flip(p, 1, True, W, H))
    assert pkg.project.flip == "horizontal"
    edit(pkg, None, lambda p: ops.turn(p, None, 2, W, H))
    assert pkg.project.strips[0].turn == 2 and both()


def test_side_by_side_the_lanes_are_shared_too():
    pkg = pair()
    ops.set_arrangement(pkg.project, "side_by_side")
    links.set_same_scan(pkg, 1, (None,))
    assert pkg.project.lanes_of(1) == pkg.project.lanes
    edit(pkg, 1, lambda p: ops.add_divider(p, 100, 30, W, H, 1))
    assert len(pkg.project.lanes.dividers) == 5 and pkg.project.lanes == pkg.project.lanes_of(1)


def test_it_is_refused_for_another_size_a_color_gel_or_a_rotation_it_cannot_follow():
    pkg = pair()
    pkg.add_strip(scan16(lambda x, y: 10 + x, 100, 80), "C.png")
    pkg.add_strip(color_png(), "D.png")

    def refusal(g, o):
        return why(lambda: links.set_same_scan(pkg, g, (o,)), ValueError, LinkError)
    assert refusal(2, None) == "gel 3 is 100×80 px and gel 1 is 120×80 px, so they can't be one scan."
    assert refusal(3, None) == refusal(None, 3) == "gel 4 is in color, so it isn't a channel of a scan."
    assert refusal(1, 1) == "gel 2 can't be the same scan as itself." and not links.has_links(pkg.project)
    pkg.project.strips[0].strict = True   # gel 2 keeps its original pixels and gel 1 is rotated
    before = pkg.project.copy()
    assert refusal(1, None) == ONE.format(2) and pkg.project == before


def test_the_other_licor_channel_is_linked_when_added():
    for name, other in (("Blot 7_700.TIF", "Blot 7_800.TIF"), ("x_800.tif", "x_700.tif"), ("_700.tif", None), ("B.png", None)):
        assert links.other_channel_name(name) == other
    pkg = GelPackage.create(RED, "Q_700.TIF")
    ops.add_tick(pkg.project, 20, 250, lane=1, gel_center_x=60)
    k = pkg.add_strip(GREEN, "q_800.tif")   # any letter case
    assert pkg.project.strips[k - 1].same_scan_as == "Q_700.TIF" and full_ticks(pkg.project, k) == full_ticks(pkg.project, None)
    u = pkg.add_strip(GREEN, "U.png")   # not for another name, another size or a colour image
    assert pkg.project.strips[u - 1].same_scan_as is None
    for data in (scan16(lambda x, y: x, 100, 80), color_png()):
        odd = GelPackage.create(RED, "Z_700.png")
        odd.add_strip(data, "Z_800.png")
        assert odd.project.strips[0].same_scan_as is None
    o = pkg.add_overlay(None, k)   # an overlay of the two joins their link and leaves it as it is
    assert pkg.project.strips[k - 1].same_scan_as == "Q_700.TIF" and links.group_of(pkg.project, k).overlay == o
    assert links.group_of(pkg.project, None).members == [0, k, o]


def test_the_channels_stay_linked_with_the_overlay_off_or_gone():
    pkg = GelPackage.create(RED, "Q_700.TIF")
    k = pkg.add_strip(GREEN, "Q_800.TIF")
    o = pkg.add_overlay(None, k)
    channels = [LinkGroup(None, [0], [k])]
    off = pkg.project.copy()
    off.strips[o - 1].overlay.linked = False   # takes only the overlay out
    assert link_groups(off) == channels and off.strips[k - 1].same_scan_as == "Q_700.TIF"
    t = off.copy()
    ops.turn(t, None, 1, W, H)
    t = following_links(t, off, None, size)
    assert (t.turn, t.strips[k - 1].turn, t.strips[o - 1].turn) == (1, 1, 0)
    pkg.remove_strip(o)
    assert link_groups(pkg.project) == channels and pkg.project.strips[k - 1].same_scan_as == "Q_700.TIF"


def test_channels_and_overlays_are_not_called_separate_scans():
    def note(pkg):
        w = WorkingImage(SourceImage(pkg.image_data), pkg.project)
        return StackedFigure(pkg.project, w, strip_images(pkg)).info().description
    pkg = package("S_700.png", "S_800.png")
    n = note(pkg)
    assert " 2 gels, top to bottom, with a black line between each:" in n and "separately" not in n and "Gels 1 and 2 are channels of one scan." in n
    pkg.add_overlay(None, 1)
    n = note(pkg)
    assert " 3 gels, top to bottom," in n and "separately" not in n and "Gels 1 and 2 are channels of one scan." in n
    assert "Gel 3 was made by GelScribe from S_700.png (red) and S_800.png (green)" in n
    two = package("A.png", "B.png")   # an overlay of two gels nobody said are one scan: nothing is claimed about them
    assert " 2 separately scanned gels, top to bottom," in note(two)
    two.add_overlay(None, 1)
    n = note(two)
    assert " 3 gels, top to bottom," in n and "separately" not in n and "one scan" not in n and "\u2014" not in n


# ---------------------------------------------------------------------------------------------------- what new scans start with


C700, C800 = raw_scan(900), raw_scan(300)


def zipped(stem="X") -> bytes:
    return make_zip([(f"{stem}/{stem}_700.TIF", C700), (f"{stem}/{stem}_800.TIF", C800)])


def test_both_channels_without_the_overlay_are_linked():
    pkg = GelPackage.create_from_licor_zip(zipped(), "X.zip", overlay=False)
    p = pkg.project
    assert p.image == "X_700.TIF" and [s.image for s in p.strips] == ["X_800.TIF"] and pkg.strip_data(1) == C800
    assert p.strips[0].overlay is None and p.strips[0].same_scan_as == "X_700.TIF" and link_groups(p) == [LinkGroup(None, [0], [1])]
    made = GelPackage.create(C700, "X_700.TIF")   # the same project as opening the 700 and adding the 800
    made.add_strip(C800, "X_800.TIF")
    assert made.project == p
    assert len(GelPackage.create_from_licor_zip(zipped(), "X.zip").project.strips) == 2   # the overlay is still the default


def test_raw_scans_start_inverted_when_asked():
    plain = GelPackage.create_from_licor_zip(zipped(), "X.zip").project
    inv = GelPackage.create_from_licor_zip(zipped(), "X.zip", invert_raw=True).project
    assert not plain.display.invert and not plain.strips[0].display.invert and inv.display.invert and inv.strips[0].display.invert
    assert not inv.strips[1].display.invert   # the overlay is made by GelScribe, not scanned
    back = inv.copy()
    back.display.invert = back.strips[0].display.invert = False
    assert back == plain   # nothing else changes: the bands stay bright in the scanner's values
    assert GelPackage.create_from_licor_zip(zipped(), "X.zip", "first", invert_raw=True).project.display.invert
    added = GelPackage.create(C700, "X_700.TIF")
    k = added.add_strip(C800, "X_800.TIF", invert_raw=True)
    assert added.project.strips[k - 1].display.invert and not added.project.display.invert
    picture = gel_png(60, 40)   # only raw scans are
    assert not GelPackage.create(picture, "S_700.png", invert_raw=True).project.display.invert
    k = added.add_strip(picture, "B.png", invert_raw=True)
    assert not added.project.strips[k - 1].display.invert


def test_inverted_bands_are_found_snapped_and_measured_as_before():
    yy, xx = np.mgrid[0:32, 0:48]
    lane = ((xx >= 6) & (xx <= 17)) | ((xx >= 28) & (xx <= 39))
    band = ((yy >= 9) & (yy <= 12)) | ((yy >= 21) & (yy <= 24))
    data = tiff(np.where(lane & band, 1500, 40).astype(np.float16), tile=(16, 16))
    plain, inv = (GelPackage.create(data, "B_700.TIF", invert_raw=i).project for i in (False, True))
    assert inv.display.invert and not inv.display.bands_dark and not plain.display.bands_dark
    wp, wi = WorkingImage(source(data), plain), WorkingImage(source(data), inv)
    dp, di = wp.darkness(False), wi.darkness(False)
    assert np.array_equal(dp, di) and ops.bands_look_dark(wi) is False
    assert abs(detect.snap_band(di, 11.5, 13, 12) - 10.5) < 1.5 and detect.snap_band(di, 11.5, 13, 12) == detect.snap_band(dp, 11.5, 13, 12)
    mp, mi = (ops.measure(PixelRect(6, 7, 18, 15), w, False, Measurements()) for w in (wp, wi))
    assert mi.signal > 0 and mi.signal == mp.signal and mi.mean == mp.mean
    # Keep original pixels (a new project's start): inverted on screen only, the export keeps the scanner's values
    assert inv.strict and np.array_equal(wi.figure_image(inv), wp.figure_image(plain))
    assert not np.array_equal(wi.view_image(inv), wp.view_image(plain))
    inv.strict = plain.strict = False   # without it the export is inverted too
    assert not np.array_equal(wi.figure_image(inv), wp.figure_image(plain))


# ---------------------------------------------------------------------------------------------------- the command line


@pytest.fixture
def b(tmp_path):
    return Bench(tmp_path / "bench")


@pytest.fixture
def four(b):
    """gel.png has the lanes; R.png, G.png (the same size, lanes 20 px to the right) and their overlay are gels 2, 3 and 4."""
    c = [80 + 70 * i for i in range(8)]
    b.file("R.png").write_bytes(gel_png(620, 160, c, [60, 110]))
    b.file("G.png").write_bytes(gel_png(620, 160, c, [60, 110], base=210))
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--auto-lanes", 8, "--add-gel", "R.png", "--add-gel", "G.png", "--add-overlay", "2,3")
    return b


def test_a_change_to_one_goes_to_all_three(four):
    def strips():
        return four.json()["strips"]
    assert strips()[2]["overlay"]["linked"] is True
    four.ok("edit", "P.gelscribe", "--gel", 4, "--crop", "10,12,600,150", "--flip", "horizontal")
    for s in strips():
        assert [s[k] for k in ("left", "top", "right", "bottom", "flip")] == [10, 12, 600, 150, "horizontal"]
    four.ok("edit", "P.gelscribe", "--gel", 2, "--align", "auto")   # the found shift and stretch go to all three
    s = strips()
    assert s[0]["shift"] == s[1]["shift"] == s[2]["shift"] != 0 and s[0]["scale"] == s[2]["scale"]
    assert "crop" not in four.json()   # the gel with the lanes isn't one of them
    four.ok("edit", "P.gelscribe", "--gel", 3, "--turn", 180, "--rows", "20,140", "--shift", 7)
    for s in strips():   # (the half turn mirrored the columns)
        assert [s[k] for k in ("turn", "top", "bottom", "shift", "left", "right")] == [2, 20, 140, 7, 20, 610]


def test_the_switch_and_its_messages(four):
    r = four.run("edit", "P.gelscribe", "--gel", 2, "--linked", "on")
    assert r.status == 1 and r.err == "gelscribe: gel 2 is not an overlay, so it has nothing to link.\n"
    assert four.run("edit", "P.gelscribe", "--linked", "on").status == 1
    assert four.run("edit", "P.gelscribe", "--gel", 4, "--linked", "maybe").status == 1
    four.ok("edit", "P.gelscribe", "--gel", 4, "--linked", "off")
    assert "linked" not in four.json()["strips"][2]["overlay"]
    four.ok("edit", "P.gelscribe", "--gel", 2, "--rotate", 2, "--crop", "5,5,500,150")
    s = four.json()["strips"]
    assert s[1]["rotate_deg"] == 0 and "left" not in s[2]
    four.ok("edit", "P.gelscribe", "--gel", 4, "--linked", "on")   # green and the overlay like red
    for s in four.json()["strips"][1:]:
        assert (s["rotate_deg"], s["left"], s["right"]) == (2, 5, 500)


def test_a_rotation_is_refused_on_the_command_line_while_one_keeps_its_pixels(four):
    four.ok("edit", "P.gelscribe", "--gel", 3, "--strict", "on")
    r = four.run("edit", "P.gelscribe", "--gel", 2, "--rotate", 1.5)
    assert r.status == 1 and r.err == f"gelscribe: {ONE.format(3)}\n"
    four.ok("edit", "P.gelscribe", "--gel", 2, "--strict", "on")
    before = four.bytes()
    r = four.run("edit", "P.gelscribe", "--gel", 4, "--rotate", 1.5)
    assert r.status == 1 and MANY.format("2 and 3") in r.err and four.bytes() == before


def test_same_scan_as_links_refuses_and_unlinks(b):
    c = [60 + 70 * i for i in range(5)]
    b.file("A.png").write_bytes(gel_png(420, 160, c, [60, 110]))
    b.file("B.png").write_bytes(gel_png(420, 160, noise=3))
    b.file("C.png").write_bytes(gel_png(500, 220, c, [90]))
    b.file("D.png").write_bytes(color_png(420, 160))
    b.ok("new", "A.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--ticks", "60,110", "--add-gel", "B.png", "--add-gel", "C.png", "--add-gel", "D.png")
    assert "same_scan_as" not in b.json()["strips"][0]
    b.ok("edit", "P.gelscribe", "--gel", 2, "--same-scan-as", 1)
    s = b.json()["strips"][0]
    assert s["same_scan_as"] == "A.png" and s["own_ladder"] is True
    for args, said in ((["--gel", 3, "--same-scan-as", 1], "gel 3 is 500×220 px and gel 1 is 420×160 px, so they can't be one scan."),
                       (["--gel", 4, "--same-scan-as", 1], "gel 4 is in color, so it isn't a channel of a scan."),
                       (["--same-scan-as", 1], "--same-scan-as is for one gel: say which with --gel N")):
        r = b.run("edit", "P.gelscribe", *args)
        assert r.status == 1 and r.err == f"gelscribe: {said}\n"
    b.ok("edit", "P.gelscribe", "--gel", 2, "--same-scan-as", "none")
    assert "same_scan_as" not in b.json()["strips"][0]


def test_same_scan_as_from_the_gel_with_the_lanes_keeps_its_work(b):
    shutil.copy(b.file("gel.png"), b.file("A.png"))
    shutil.copy(b.file("gel.png"), b.file("B.png"))
    b.ok("new", "A.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--crop", "10,20,600,150", "--no-snap", "--ticks", "60,110", "--add-gel", "B.png")
    r = b.ok("edit", "P.gelscribe", "--gel", 1, "--same-scan-as", 2)
    assert "Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes." in r.err
    p = b.project()
    assert p.same_scan_as is None and p.strips[0].same_scan_as == "A.png"
    assert p.crop == PixelRect(10, 20, 600, 150) and tick_ys(p, None) == tick_ys(p, 1) == [60, 110] and sides(p.strips[0]) == [10, 20, 600, 150]
    b.ok("edit", "P.gelscribe", "--gel", 1, "--same-scan-as", "none")   # from gel 1 unlinks too
    assert not links.has_links(b.project())


@pytest.mark.parametrize("path", ["zip", "zip without overlay", "add gel", "add gel then overlay"])
def test_gel_2_follows_gel_1_however_the_channels_came_in(b, path):
    b.file("X_700.TIF").write_bytes(C700)
    b.file("X_800.TIF").write_bytes(C800)
    b.file("X.zip").write_bytes(zipped())
    if path.startswith("zip"):
        b.ok("new", "X.zip", *(["--no-overlay"] if path != "zip" else []), "-o", "P.gelscribe")
    else:
        b.ok("new", "X_700.TIF", "-o", "P.gelscribe")
        b.ok("edit", "P.gelscribe", "--add-gel", "X_800.TIF")
        if path != "add gel":
            b.ok("edit", "P.gelscribe", "--add-overlay", "1,2")
    overlay = path in ("zip", "add gel then overlay")
    p = b.project()
    assert p.strips[0].image == "X_800.TIF" and links.same_scan_linked(p, None) == (1,) and len(p.strips) == (2 if overlay else 1)
    if overlay:
        b.ok("edit", "P.gelscribe", "--remove-gel", 3)
        assert len(b.project().strips) == 1 and links.same_scan_linked(b.project(), None) == (1,)
    b.ok("edit", "P.gelscribe", "--crop", "4,3,44,29")
    assert sides(b.project().strips[0]) == [4, 3, 44, 29]
    b.ok("edit", "P.gelscribe", "--strict", "off")
    b.ok("edit", "P.gelscribe", "--gel", 2, "--strict", "off")
    b.ok("edit", "P.gelscribe", "--rotate", 1.5)
    assert b.project().rotate_deg == b.project().strips[0].rotate_deg == 1.5
    b.ok("edit", "P.gelscribe", "--no-snap", "--ticks", 15)
    assert len(tick_ys(b.project(), None)) == 1 and tick_ys(b.project(), 1) == tick_ys(b.project(), None)


def test_new_without_the_overlay(b):
    b.file("Blot 4.zip").write_bytes(zipped("Blot 4"))
    assert b.ok("new", "Blot 4.zip", "--no-overlay").err == "gel 1: Blot 4_700.TIF\ngel 2: Blot 4_800.TIF\n"
    p = b.project("Blot 4.gelscribe")
    assert p == GelPackage.create_from_licor_zip(zipped("Blot 4"), "Blot 4.zip", overlay=False).project
    r = b.run("new", "gel.png", "--no-overlay")   # only for a zip
    assert r.status == 1 and r.err == "gelscribe: --no-overlay is only for a LI-COR zip.\n" and r.out == ""


def test_ticks_replace_the_ones_find_ladder_made(b):
    b.lanes()
    b.ok("edit", "P.gelscribe", "--preset", "thermo-pageruler-plus")
    b.ok("edit", "P.gelscribe", "--find-ladder", 1)
    found = b.project()
    assert len(ticks(found)) == 2   # the bands at rows 60 and 110
    b.ok("edit", "P.gelscribe", "--figure", 1, "--no-snap", "--ticks", "30,80,130")
    t = ticks(b.project())
    # sizes from the ladder's list, top down, as guesses
    assert [x.y for x in t] == [30, 80, 130] and [x.size for x in t] == found.ladder.sizes[:3] and all(x.auto for x in t)
    b.ok("edit", "P.gelscribe", "--no-snap", "--ticks", 50)
    assert [(x.y, x.size) for x in ticks(b.project())] == [(50, found.ladder.sizes[0])]


def test_only_the_ticks_of_the_gel_acted_on_and_its_linked_channel_change(b):
    b.two_gels()
    b.ok("edit", "P.gelscribe", "--no-snap", "--ticks", "40,90")
    b.ok("edit", "P.gelscribe", "--gel", 2, "--no-snap", "--ticks", "50,100,150")
    b.ok("edit", "P.gelscribe", "--gel", 2, "--no-snap", "--ticks", 70)
    assert tick_ys(b.project()) == [40, 90] and tick_ys(b.project(), 1) == [70]
    shutil.copy(b.file("gel.png"), b.file("S_700.png"))
    shutil.copy(b.file("gel.png"), b.file("S_800.png"))
    b.ok("new", "S_700.png", "-o", "L.gelscribe")
    b.ok("edit", "L.gelscribe", "--add-gel", "S_800.png")
    b.ok("edit", "L.gelscribe", "--no-snap", "--ticks", "60,110")
    b.ok("edit", "L.gelscribe", "--no-snap", "--ticks", "30,80")
    assert tick_ys(b.project("L.gelscribe")) == tick_ys(b.project("L.gelscribe"), 1) == [30, 80]
    b.ok("edit", "L.gelscribe", "--gel", 2, "--no-snap", "--ticks", 45)
    assert tick_ys(b.project("L.gelscribe")) == tick_ys(b.project("L.gelscribe"), 1) == [45]
