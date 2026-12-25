"""One size put right by the user, and the guesses that follow it (the Mac's SettleGuessesTests)."""
import math
import time

from gelscribe.core import ops
from gelscribe.core.model import GelProject, GelStrip, Ladder, LadderBand

LIST = [250, 150, 100, 75, 50, 37, 25, 20, 15, 10]


def rows(sizes):
    """Rows where these sizes run on a gel whose log(size) falls evenly down the lane."""
    return [math.floor(100 + 500 * math.log10(250 / s) + 0.5) for s in sizes]


def project(real):
    """A ladder whose bands are those of real, sized from the top of the list as guesses."""
    p = GelProject()
    p.ladder = Ladder(sizes=list(LIST))
    p.ladder.bands = [LadderBand(y, s, auto=True) for y, s in zip(rows(real), LIST)]
    return p


def correct(p, i, size):
    b = p.ladder.bands[i]
    b.size, b.auto = size, False
    return ops.settle_guesses(p, b, LIST, [])


def sizes(p):
    return [b.size for b in p.ladder.bands]


def test_one_correction_puts_the_others_right_when_the_top_bands_are_missing():
    for gone in (1, 2, 3):
        real = LIST[gone:]
        for i, size in enumerate(real):
            p = project(real)
            assert correct(p, i, size) == len(real) - 1
            assert sizes(p) == real
            assert sum(b.auto for b in p.ladder.bands) == len(real) - 1   # the others are still guesses


def test_a_band_missing_inside_is_left_out_where_the_gap_is():
    real = [250, 150, 100, 50, 37, 25, 20, 15, 10]   # no 75
    p = project(real)
    assert correct(p, 5, 25) == 5
    assert sizes(p) == real


def test_sizes_the_user_set_never_change():
    p = project(LIST[1:])
    p.ladder.bands[8].size, p.ladder.bands[8].auto = 12, False   # typed, and not in the list
    assert correct(p, 0, 150) == 7
    assert sizes(p) == [150, 100, 75, 50, 37, 25, 20, 15, 12]
    # two of the user's sizes that can't both be right in this order: only the typed one changes
    p = project(LIST[1:])
    p.ladder.bands[1].auto = False   # confirmed as 150
    before = sizes(p)
    assert correct(p, 0, 75) == 0
    assert sizes(p) == [75] + before[1:]


def test_a_size_that_is_not_in_the_list_and_a_skipped_tick_change_nothing_else():
    p = project(LIST[1:])
    assert correct(p, 0, 160) == 0
    b = p.ladder.bands[3]
    b.ignore, b.size, b.auto = True, None, False
    assert ops.settle_guesses(p, b, LIST, []) == 0
    assert ops.settle_guesses(p, LadderBand(100, 150), LIST, []) == 0   # not one of the project's
    assert correct(p, 0, 150) == 7   # the skipped one stays skipped when another is put right
    assert b.size is None and b.ignore


def test_a_band_at_the_bottom_with_no_size_left_loses_its_guess():
    # the top band is missing and the dye front was ticked as the last one
    p = project(LIST[1:])
    p.ladder.bands.append(LadderBand(900, 10, auto=True))
    assert correct(p, 0, 150) == 9
    assert sizes(p) == LIST[1:] + [None]
    assert p.ladder.bands[-1].auto is False


def test_gels_under_it_that_carry_the_ladder_on_follow():
    p = GelProject()
    p.strips = [GelStrip(image="b.png")]
    p.ladder = Ladder(sizes=list(LIST))
    top, under = [150, 100, 75, 50], [37, 25, 20, 15, 10]
    p.ladder.bands = ([LadderBand(y, s, auto=True) for y, s in zip(rows(top), LIST)]
                      + [LadderBand(y - 400, s, auto=True, strip=1) for y, s in zip(rows(under), LIST[4:])])
    assert correct(p, 0, 150) == 8
    assert sizes(p) == top + under


def test_a_long_list_of_ones_own_is_quick():
    long = [1000.0 - 4 * i for i in range(200)]
    start = time.perf_counter()
    r = ops.sizes_agreeing([i * 8.0 for i in range(100)], {40: 60}, 0, 200, [long])
    assert len(r) == 100 and r[40] == 60
    assert time.perf_counter() - start < 6
