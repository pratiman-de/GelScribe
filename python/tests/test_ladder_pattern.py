"""Find Bands on the ladders that went wrong before. PageRuler Prestained is named by its pattern, so a band missed anywhere never
shifts the sizes below it; other ladders go by the spacing (mirrors LadderPatternTests, the ladder parts of DetectFixTests, and
OwnLadderSwitch in LinkRulesTests.swift). Every picture is made here."""
import copy
import math

import numpy as np
import pytest

from gelscribe.core import detect, ladder_pattern, ladders, ops
from gelscribe.core.ladder_pattern import PAGERULER_PRESTAINED, Peak
from gelscribe.core.model import GelProject, GelStrip, Ladder, LadderBand, LaneDivider, PixelRect
from test_find_lanes_v2 import Noise, lcg, signal_map, working

MES = [140, 115, 80, 70, 50, 40, 30, 25, 15, 10]
TRIS_GLYCINE = [180, 130, 100, 70, 55, 40, 35, 25, 15, 10]
ROWS = [75, 97, 140, 183, 232, 282, 340, 388, 473, 557]


def lane_map(strengths: dict = {}, lean=0.0, h=620, w=200) -> np.ndarray:
    """A ladder lane at column 60 (at row 0) running lean columns right per row, the 70 band next to nothing; strengths: other
    strengths, by the band's index."""
    px = (lcg(9, w * h, 1_664_525, 1_013_904_223, 32) >> np.uint32(8)).astype(np.float32).reshape(h, w) / (1 << 24) * np.float32(0.8)
    y = np.arange(h)
    down = sum(strengths.get(k, 5 if k == 3 else 200) * np.exp(-((y - r) / 4) ** 2 / 2) for k, r in enumerate(ROWS))
    inside = np.abs(np.arange(w)[None, :] - (60 + lean * y)[:, None]) <= 20
    return px + (inside * down[:, None]).astype(np.float32)


def project(width=50):
    p = GelProject()
    p.lanes.centers = [60]
    p.lanes.width = width
    return p


def find(p, m, sizes=MES, rows=(0, 620), strip=None):
    r = ops.find_ladder_bands(p, m, strip, 1, sizes, rows, 100)
    assert r is not None
    return r


def check(p, without=()):
    got = {b.size: b.y for b in p.ladder.bands if b.size is not None}
    for k, y in enumerate(ROWS):
        if k in without:
            assert MES[k] not in got
        else:
            assert abs(got[MES[k]] - y) <= 4, f"{MES[k]} at {got[MES[k]]}, not {y}"


# ---------------------------------------------------------------------------------------------------- the pattern


def test_a_weak_band_of_the_top_pair_does_not_shift_the_rest():
    # the second band of the pair at a tenth of the others, below what counts as a band by itself, and 70 next to nothing
    p = project()
    r = find(p, lane_map({1: 20}))
    check(p)
    assert r.assigned and r.found == 10 and not r.skipped and all(b.auto for b in p.ladder.bands)


@pytest.mark.parametrize("k", [1, 3, 5])
def test_a_band_that_is_gone_is_left_out_and_said(k):
    p = project()
    r = find(p, lane_map({k: 0}))
    check(p, without=[k])
    assert r.skipped == [MES[k]] and len(p.ladder.bands) == 9
    assert f"No band was found for {MES[k]}, so the sizes skip it." in r.summary(10)


@pytest.mark.parametrize("lean", [-0.03, 0.03])
def test_the_ladder_is_followed_where_it_leans_out_of_its_lane(lean):
    p = project()
    find(p, lane_map(lean=lean))
    check(p)


def test_with_the_top_cropped_off_the_sizes_still_fit():
    p = project()
    p.crop = PixelRect(0, 118, 200, 620)
    r = find(p, lane_map(), rows=(118, 620))
    check(p, without=[0, 1])
    assert not r.skipped   # they aren't missing: the figure doesn't show them


def test_wrong_guesses_from_before_are_put_right():
    # what handing sizes out from the top made of this ladder: 115 on the 80 band, and so on down
    p = project()
    p.ladder = Ladder(sizes=list(MES), bands=[LadderBand(y, s, auto=True) for y, s in
                                              zip([75, 140, 232, 282, 340, 388, 473, 557], [140, 115, 80, 70, 50, 40, 25, 15])])
    r = find(p, lane_map({1: 20}))
    check(p)
    assert r.added == 2 and len(p.ladder.bands) == 10


def test_a_confirmed_size_and_other_ladders_are_left_to_the_old_way():
    p = project()
    p.ladder = Ladder(sizes=list(MES), bands=[LadderBand(75, 200)])
    r = find(p, lane_map())
    assert not r.assigned and [b.size for b in p.ladder.bands if b.size is not None] == [200]
    # a list that isn't this ladder's: from the top, as before
    other = [200, 150, 100, 75, 50, 37, 25, 20, 15, 10]
    q = project()
    find(q, lane_map({3: 200}), other)
    assert [b.size for b in q.ladder.bands] == other


def test_a_tick_marked_as_no_ladder_band_stays_one():
    p = project()
    p.ladder = Ladder(sizes=list(MES), bands=[LadderBand(141, None, ignore=True)])
    find(p, lane_map())
    check(p, without=[2])
    assert [b.y for b in p.ladder.bands if b.ignore] == [141] and len(p.ladder.bands) == 10


def test_bands_that_are_no_ladder_are_not_made_one():
    even = [Peak(60 + 55 * i, 1) for i in range(9)]
    for peaks in (even, [], even[:4]):
        assert PAGERULER_PRESTAINED.fit(peaks, (0, 620)) is None
    # a flat picture, and one narrower than a lane
    flat = np.zeros((40, 8), dtype=np.float32)
    assert ladder_pattern.pattern_bands(PAGERULER_PRESTAINED, flat, detect.LaneLine(4, 0, 50), (0, 40)) is None


def test_the_lane_leans_as_its_dividers_do():
    p = GelProject()
    p.lanes.dividers = [LaneDivider(100, 160, 50), LaneDivider(200, 260, 50)]
    p.sync_lane_centers(400, 600)
    line = ops.lane_line(p, None, 2, 400, 600)
    assert line.x == 150 and line.lean == pytest.approx(0.1) and line.x_at(300) == pytest.approx(180)
    p.lanes.dividers = [LaneDivider(100, 100, 50), LaneDivider(200, 200, 50)]
    p.sync_lane_centers(400, 600)
    assert ops.lane_line(p, None, 2, 400, 600) == (150, 0, 85)
    assert ops.lane_line(p, None, 9, 400, 600) is None


# ---------------------------------------------------------------------------------------------------- the spacing

#: rows of the bands on three gels, the fourth (70) very faint, the last gel cut off at the bottom
LADDERS = [[81, 101, 140, 180, 225, 271, 328, 371, 448, 528], [62, 80, 120, 160, 212, 261, 316, 362, 440, 521],
           [114, 155, 229, 299, 395, 486, 577, 645]]


def spaced(rows, faint=None) -> np.ndarray:
    """The ladder with bands at rows; faint: the height of the fourth (0 = not there)."""
    bands = [(y, 357 if i != 3 or faint is None else faint) for i, y in enumerate(rows)]
    return signal_map(120, int(rows[-1] + 60), [(60, 1, bands)], 22, 0.8, sigma=3)


def seek(p, m, sizes, strip=None):
    r = ops.find_ladder_bands(p, m, strip, 1, sizes, (0, m.shape[0]), 60)
    assert r is not None
    return r


def given(p, rows, strip=None) -> dict:
    """The size given to each row (rows as the nearest of rows)."""
    return {min(rows, key=lambda y: abs(y - b.y)): b.size or 0 for b in p.ladder.bands if b.strip == strip}


@pytest.mark.parametrize("sizes", [MES, TRIS_GLYCINE], ids=["mes", "tris-glycine"])
@pytest.mark.parametrize("rows", LADDERS, ids=["a", "b", "c"])
def test_the_fourth_band_faint_a_trace_or_gone(rows, sizes):
    for height in (6, 9, 13):   # about 2 to 5 percent of the saturated bands
        p = project(48)
        r = seek(p, spaced(rows, height), sizes)
        assert given(p, rows) == dict(zip(rows, sizes)), height
        assert len(r.faint) == 1 and not r.skipped and all(b.auto for b in p.ladder.bands)
    # about 1 percent of the strong bands and thinner: too little to go by alone, but just where 70 belongs
    m = spaced(rows, 0)
    m[:, 38:82] += (2.5 * np.exp(-((np.arange(len(m)) - rows[3]) / 2) ** 2 / 2)).astype(np.float32)[:, None]
    p = project(48)
    r = seek(p, m, sizes)
    assert given(p, rows) == dict(zip(rows, sizes)) and len(r.faint) == 1 and not r.skipped
    # not there: its size is left out
    p = project(48)
    r = seek(p, spaced(rows, 0), sizes)
    assert given(p, rows) == {y: s for y, s in zip(rows, sizes) if y != rows[3]} and r.skipped == [70]


@pytest.mark.parametrize("sizes", [MES, TRIS_GLYCINE], ids=["mes", "tris-glycine"])
@pytest.mark.parametrize("off", [2, 3])
@pytest.mark.parametrize("n", [0, 1])
def test_bands_that_ran_off_the_bottom_skip_nothing(n, off, sizes):
    rows = LADDERS[n][:-off]
    p = project(48)
    r = seek(p, spaced(rows), sizes)
    assert given(p, rows) == dict(zip(rows, sizes)) and not r.skipped and not r.faint


def test_the_summary_names_a_gel_system_that_fits_better_and_keeps_the_list_in_use():
    rows = LADDERS[0]
    p = project(48)
    line = seek(p, spaced(rows), TRIS_GLYCINE).summary(10)
    assert [b.size for b in p.ladder.bands] == TRIS_GLYCINE
    assert "NuPAGE Bis-Tris 4–12%, MES" in line and "which gel and buffer" in line
    # the list that fits is in use, or the ladder isn't one the library knows: nothing to say
    for sizes in (MES, [s * 1.01 for s in TRIS_GLYCINE]):
        assert "buffer" not in seek(project(48), spaced(rows), sizes).summary(10)


def test_each_gel_with_its_own_ladder_is_checked_and_the_others_are_left_alone():
    rows, other = LADDERS[0], LADDERS[1]
    p = project(48)
    p.strips = [GelStrip(image="b.png")]
    p.strips[0].own_ladder = True
    seek(p, spaced(rows, 0), MES)
    first = given(p, rows)
    assert first[225] == 50 and first[528] == 10
    r = seek(p, spaced(other, 9), MES, strip=1)
    assert given(p, rows) == first   # the size left out on gel 1 stays left out
    assert given(p, other, 1) == dict(zip(other, MES)) and r.assigned and len(r.faint) == 1
    # a tick deleted on gel 1 comes back, and 70 is still left out
    p.ladder.bands = [b for b in p.ladder.bands if not (b.strip is None and b.size == 40)]
    seek(p, spaced(rows, 0), MES)
    assert given(p, rows) == first


def test_a_gel_that_carries_the_ladder_on_takes_the_next_sizes():
    # a cut membrane: the top piece ends at 40, the lower one goes on with 30
    rows = LADDERS[0]
    top, low = rows[:6], [y - 270 for y in rows[6:]]
    p = project(48)
    p.strips = [GelStrip(image="b.png")]
    seek(p, spaced(top, 9), MES)
    assert given(p, top) == dict(zip(top, MES))
    seek(p, spaced(low, 357), MES, strip=1)
    assert given(p, low, 1) == dict(zip(low, MES[6:])) and given(p, top) == dict(zip(top, MES))
    # the lower piece found first: it moves down the list when the top one is found
    q = project(48)
    q.strips = [GelStrip(image="b.png")]
    seek(q, spaced(low, 357), MES, strip=1)
    seek(q, spaced(top, 9), MES)
    assert given(q, low, 1) == given(p, low, 1) and given(q, top) == given(p, top)


@pytest.mark.parametrize("faint, want", [(1500, MES), (0, [s for s in MES if s != 70])])
def test_a_preset_first_and_the_same_again_changes_nothing(faint, want):
    # a scan with a ladder in the first of three lanes, dark on light, as the command line does it
    y, x = np.arange(600), np.arange(300)
    v = sum((faint if i == 3 else 40000) * np.exp(-((y - r) / 3) ** 2 / 2) for i, r in enumerate(LADDERS[0]))
    px = 60000 + 40 * Noise(3).normal(600 * 300).reshape(600, 300) - np.minimum(v, 50000)[:, None] * (np.abs(x - 50) <= 22)
    p = GelProject(image="S.tif")
    w = working(px.astype(np.uint16))
    ops.set_dividers(p, [100, 200], 300, 600)
    pr = ladders.preset("thermo-pageruler-prestained")
    for again in (False, True):
        before = copy.deepcopy(p)
        if p.ladder is None:
            p.ladder = Ladder()
        p.ladder.system = pr.system("bt-4-12-mes").name
        ops.apply_preset(p, pr)
        r = ops.find_ladder_bands(p, w.darkness(True), None, 1, ops.ladder_sizes(p, None), (0, 600), 150, reassign=True)
        assert [b.size for b in p.ladder.bands] == want and r.assigned
    assert p == before


# ---------------------------------------------------------------------------------------------------- another ladder, own ladders


def test_another_ladder_sizes_the_ticks_again_as_guesses():
    a, b = ladders.preset("thermo-pageruler-prestained"), next(q for q in ladders.BUILTIN if q.id != "thermo-pageruler-prestained")
    p = project()
    p.crop = PixelRect(0, 50, 200, 400)
    p.ladder = Ladder(name=a.display_name, sizes=list(MES), bands=[LadderBand(10, 250), LadderBand(100, 140), LadderBand(200, 115)])
    ops.apply_preset(p, a)   # the same ladder: a tick the crop hides keeps its size
    assert p.ladder.bands[0].size == 250
    ops.apply_preset(p, b)
    want = (b.systems[0].sizes if b.systems else b.sizes)[:2]
    assert [t.size for t in p.ladder.bands] == [None] + want
    assert [t.auto for t in p.ladder.bands] == [False, True, True] and p.ladder.name == b.display_name


def test_own_ladder_gives_new_sizes_only_to_the_gels_it_concerns():
    p = project()
    p.strips = [GelStrip(image=n) for n in ("b.png", "c.png", "d.png")]
    # gel 1's faint 70 was skipped by Find Bands; gel 2 carries on after 55; gel 3 has its own ladder with a skip of its own
    p.strips[1].own_ladder = True
    p.ladder = Ladder(sizes=[250, 130, 100, 70, 55, 35, 25], bands=[
        LadderBand(10, 250), LadderBand(20, 130), LadderBand(30, 100), LadderBand(50, 55),
        LadderBand(10, 35, strip=1), LadderBand(20, 25, strip=1),
        LadderBand(10, 250, strip=2), LadderBand(20, 100, strip=2), LadderBand(30, 70, strip=3)])

    def sizes(*gels):
        return [[b.size for b in p.ladder.bands if b.strip == g] for g in gels]
    ops.set_own_ladder(p, 1, True)
    assert sizes(None, 1, 2, 3) == [[250, 130, 100, 55], [250, 130], [250, 100], [70]]
    ops.set_own_ladder(p, 1, False)   # carries on after gel 1's last size again, not after a count of four
    assert sizes(None, 1, 2, 3) == [[250, 130, 100, 55], [35, 25], [250, 100], [70]]
    # the gels that carry the changed one on go with it
    ops.set_own_ladder(p, 3, True)
    assert sizes(2, 3) == [[250, 100], [250]]
    ops.set_own_ladder(p, 2, False)
    assert sizes(None, 1, 2, 3) == [[250, 130, 100, 55], [35, 25], [None, None], [250]]
    # the top gel starts its group either way
    before = copy.deepcopy(p.ladder)
    ops.set_own_ladder(p, None, True)
    assert p.own_ladder and p.ladder == before
    # no ladder yet: only the flag, unless a preset gives the list
    bare = GelProject(strips=[GelStrip(image="c.png")])
    ops.set_own_ladder(bare, 1, True)
    assert bare.strips[0].own_ladder and bare.ladder is None


def test_the_spacing_needs_enough_bands():
    assert ops.missing_band([100, 200, 300, 420], [150], MES) is None
    assert ops.missing_band(LADDERS[0][:3] + LADDERS[0][4:6], [], MES) is None   # five bands: no size is left out
    assert math.isinf(ops.ladder_roughness([1, 2, 3], MES))
