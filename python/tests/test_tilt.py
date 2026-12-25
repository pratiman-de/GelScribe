"""How far a gel is turned, judged from its bands (the Mac's TiltTests)."""
import math

import numpy as np
import pytest

from gelscribe.core.image import rotated
from gelscribe.core.model import PixelRect
from gelscribe.core.tilt import tilt, tilt_inside


class Dice:
    def __init__(self, s):
        self.s = s

    def next(self) -> float:
        self.s = (self.s * 6364136223846793005 + 1442695040888963407) % 2 ** 64
        return (self.s >> 33) / 2 ** 31


def gel(degrees, lanes=10, rows=lambda lane: [80, 170, 260, 400], bow=2.0, uneven=1.0, grain=2.0) -> np.ndarray:
    """The signal map of a gel turned by degrees (its bands fall to the right when positive): lanes lanes with the bands at rows, each
    lane's own a little higher or lower, each band bent by bow rows, and some grain."""
    dice, W, H, t = Dice(7), lanes * 80 + 60, 520, math.radians(degrees)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float64)
    dx, dy = xx - W / 2, yy - H / 2
    u, v = dx * math.cos(t) + dy * math.sin(t) + W / 2, -dx * math.sin(t) + dy * math.cos(t) + H / 2
    s = grain * np.random.default_rng(7).random((H, W))
    for l in range(lanes):
        for row in rows(l):
            y, a, x = row + uneven * (2 * dice.next() - 1), 60 + 120 * dice.next(), 70 + 80 * l
            near = np.abs(u - x) < 45
            d = v - y + bow * ((u - x) / 27) ** 2
            s += np.where(near & (np.abs(d) < 25), a * np.exp(-d * d / 40) / (1 + np.exp((np.abs(u - x) - 27) / 1.5)), 0)
    return s.astype(np.float32)


@pytest.mark.parametrize("a", [-24, -15, -10, -7, -3, -1, 0, 0.5, 2, 5, 9, 10, 12, 18, 22])
def test_finds_the_angle_it_was_turned_by(a):
    t = tilt(gel(a))
    assert t is not None and abs(t.degrees - a) < 0.3 and not t.is_rough, t


@pytest.mark.parametrize("a", [-2.0, 0, 3])
def test_lanes_with_other_bands_each_do_not_mislead(a):
    # a staircase: every lane's bands stand 12 rows under the last one's, which is no tilt
    t = tilt(gel(a, rows=lambda l: [60 + 12 * l, 250 + 12 * l]))
    assert t is not None and abs(t.degrees - a) < 0.5, t


def test_turning_by_what_it_says_levels_the_gel():
    g = gel(4)
    after = tilt(rotated(g, tilt(g).degrees, 0.0))
    assert abs(after.degrees) < 0.25


def test_nothing_to_go_by_is_no_angle():
    assert tilt(np.zeros((300, 400), np.float32)) is None
    assert tilt(gel(3, rows=lambda l: [])) is None
    assert tilt(np.full((5, 5), 9, np.float32)) is None


def test_one_strong_band_does_not_speak_for_the_gel():
    assert tilt(gel(3, rows=lambda l: [200] if l == 4 else [])) is None
    assert tilt(gel(3, rows=lambda l: [100, 300] if l == 4 else [])) is None


def test_only_what_the_crop_shows_counts():
    # the upper half leans one way, the lower half the other
    both = np.vstack([gel(3, rows=lambda l: [60, 130, 200])[:260], gel(-3, rows=lambda l: [320, 390, 460])[260:]])
    w = both.shape[1]
    up, down = tilt_inside(both, PixelRect(0, 0, w, 260)), tilt_inside(both, PixelRect(0, 265, w, 520))
    assert abs(up.degrees - 3) < 0.4 and abs(down.degrees + 3) < 0.4
    assert tilt_inside(both, PixelRect(900, 900, 950, 950)) is None
    assert tilt_inside(both, PixelRect(0, 0, math.nan, 10)) is None
