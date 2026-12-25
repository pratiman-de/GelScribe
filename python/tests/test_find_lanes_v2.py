"""Find Lanes on the pictures that went wrong before: faint, narrow and paired lanes, dust, a very bright ladder, two channels of
one scan, a crop (mirrors LaneFindingTests, CropLanesTests and the lane parts of DetectFixTests.swift). Every picture is made here."""
import io
import math
from dataclasses import dataclass
from typing import Optional

import numpy as np
import pytest
from PIL import Image

from gelscribe.core import detect, ops
from gelscribe.core.image import SourceImage, WorkingImage
from gelscribe.core.model import GelProject, GelStrip, PixelRect

# ---------------------------------------------------------------------------------------------------- pictures


def lcg(seed: int, n: int, a: int, c: int, bits: int) -> np.ndarray:
    """n steps of the Mac tests' random numbers (seed × a + c), worked out a block at a time."""
    top, block = (1 << bits) - 1, 1024
    first, x, ja, jc = [], seed, 1, 0
    for _ in range(block):
        x = (x * a + c) & top
        first.append(x)
        ja, jc = ja * a & top, (jc * a + c) & top
    kind = np.uint64 if bits == 64 else np.uint32
    rows = np.empty((-(-n // block), block), dtype=kind)
    rows[0] = first
    for i in range(1, len(rows)):
        rows[i] = rows[i - 1] * kind(ja) + kind(jc)
    return rows.ravel()[:n]


class Noise:
    """Repeatable random numbers, the ones DetectFixTests.swift draws."""

    def __init__(self, seed: int):
        self.s = seed

    def uniform(self, n: int) -> np.ndarray:
        v = lcg(self.s, n, 6_364_136_223_846_793_005, 1_442_695_040_888_963_407, 64)
        self.s = int(v[-1])
        return (v >> np.uint64(33)).astype(np.float64) / (1 << 31)

    def normal(self, n: int) -> np.ndarray:
        u = self.uniform(2 * n)
        return np.sqrt(-2 * np.log(np.maximum(1e-12, u[0::2]))) * np.cos(2 * math.pi * u[1::2])


def signal_map(w, h, lanes, half, noise, sigma=5.0, seed=42) -> np.ndarray:
    """A signal map as WorkingImage.darkness makes it: noise, lanes with soft edges, the median taken off, 0 to 255. lanes:
    (x, smear over the whole lane, [(row, height)]); above 255 a band is saturated."""
    px = noise * Noise(seed).normal(w * h).reshape(h, w)
    y = np.arange(h)
    for x, smear, bands in lanes:
        down = smear + sum((a * np.exp(-((y - r) / sigma) ** 2 / 2) for r, a in bands), np.zeros(h))
        xs = np.arange(max(0, int(x - half - 6)), min(w, int(x + half + 6)))
        px[:, xs] += down[:, None] / (1 + np.exp((np.abs(xs - x) - half) / 1.5))[None, :]
    return np.maximum(0, np.minimum(255, px) - np.sort(px, axis=None)[w * h // 2]).astype(np.float32)


def tiff(px: np.ndarray) -> bytes:
    out = io.BytesIO()
    Image.fromarray(px).save(out, "TIFF")
    return out.getvalue()


def working(px: np.ndarray) -> WorkingImage:
    return WorkingImage(SourceImage(tiff(px)), GelProject(image="m.tif"))


def right(fit, want, within=0.2) -> bool:
    return len(fit.centers) == len(want) and all(abs(a - b) < within * (want[1] - want[0]) for a, b in zip(fit.centers, want))


def check(fit, want, why, within=6.0):
    assert len(fit.centers) == len(want), f"{why}: {fit.centers}"
    assert all(abs(a - b) < within for a, b in zip(fit.centers, want)), f"{why}: {fit.centers}"


# ---------------------------------------------------------------------------------------------------- lanes in a signal map

LADDER = [(y, 250) for y in (40, 60, 90, 130, 160, 190, 240, 280, 330)]


@pytest.mark.parametrize("smear", [0.0, 1.0])
def test_lanes_loaded_in_pairs_with_empty_ones_between(smear):
    c = [72 + 60.25 * i for i in range(15)]
    lanes = [(c[0], 2, LADDER)] + [(c[i], smear, [(200, 40)]) for i in (1, 2, 5, 6, 9, 10, 12, 13)]
    m = signal_map(1004, 400, lanes, 21, 1.5)
    # the last lane is empty, so nothing in the picture shows it unless the number is given
    check(detect.lanes_in_all([m]), c[:14], "found")
    check(detect.lanes_in_all([m], 15), c, "15 asked for")


@pytest.mark.parametrize("ladder", [True, False])
def test_one_faint_band_in_each_lane(ladder):
    c = [60 + 70 * i for i in range(12)]
    lanes = [(x, 0, [(200, 12)]) for x in c]
    if ladder:
        lanes[0] = (c[0], 2, LADDER)
    m = signal_map(900, 400, lanes, 24, 1.5)
    check(detect.lanes_in_all([m]), c, "found")
    check(detect.lanes_in_all([m], 12), c, "12 asked for")


def test_narrow_lanes_and_empty_pictures():
    c = [17 + 21.5 * i for i in range(26)]
    m = signal_map(572, 200, [(x, 0, [(60, 100), (120, 60)]) for x in c], 5, 1)
    check(detect.lanes_in_all([m], 26), c, "26 lanes 21.5 px apart")
    for n in (31, 40):
        assert len(detect.lanes_in_all([m], n).centers) < 2   # they would be under 20 px apart
    # a large scan is looked at smaller, with the same result
    want = [60.0 * i for i in range(1, 7)]
    small = signal_map(420, 250, [(x, 1, [(60, 60), (150, 30)]) for x in want], 21, 1)
    large = small.repeat(5, axis=0).repeat(5, axis=1)
    for count in (None, 6):
        check(detect.lanes_in_all([small], count), want, "420 columns")
        check(detect.lanes_in_all([large], count), [5 * x for x in want], "2100 columns", 15)
    blank = np.zeros((100, 300), dtype=np.float32)
    assert not detect.lanes_in_all([blank]).centers and not detect.lanes_in_all([blank], 5).centers


@pytest.mark.parametrize("seed", [1, 2, 3])
def test_grain_and_dust_are_not_lanes(seed):
    m = signal_map(700, 300, [], 20, 1.5, seed=seed)
    at = Noise(seed + 50).uniform(16 * seed).reshape(-1, 2)
    for u, v in at:
        x, y = 5 + int(u * 690), 5 + int(v * 290)
        for dy in range(-3, 4):
            for dx in range(-3, 4):
                if dx * dx + dy * dy <= 9:
                    m[min(299, y + dy), min(699, x + dx)] = 200
    assert not detect.lanes_in_all([m]).centers
    assert not detect.lanes_in_all([m], 10).centers


# ---------------------------------------------------------------------------------------------------- lanes on a membrane


@dataclass
class Membrane:
    """A scan of a membrane as a blot scanner gives it: dark around it, brighter inside with its grain and an uneven background,
    the whole membrane leaning a little, a saturated ladder in one lane and thin bands in the others. Bright on dark, 16 bits."""
    lanes: int = 11
    pitch: float = 58
    ladder: int = 0
    loaded: Optional[tuple] = None
    #: columns of empty membrane beside the first and the last lane
    before: float = 10
    after: float = 10
    slant: float = 0.05
    band: float = 1500
    seed: int = 1

    @property
    def centers(self):
        """The lanes' middles half way down."""
        return [40 + self.before + self.pitch / 2 + self.pitch * k for k in range(self.lanes)]

    def pixels(self) -> np.ndarray:
        first, h, r = self.centers[0], 420, Noise(self.seed)
        w = int(first + self.pitch * (self.lanes - 0.5) + self.after + 40)
        t = r.uniform(2 * self.lanes)
        thin = [(110 + 60 * t[2 * k], 200 + 120 * t[2 * k + 1]) for k in range(self.lanes)]
        strength = 0.5 + r.uniform(self.lanes)
        n = r.normal(w * h).reshape(h, w)
        y, x = np.mgrid[0:h, 0:w].astype(np.float64)
        u, v = x - self.slant * (y - h / 2), y + self.slant * (x - w / 2)
        z = 3000 * (1 + 0.08 * (x / w - 0.5)) + 24 * n
        for k, c in enumerate(self.centers):
            lad = k == self.ladder
            if self.loaded is not None and k not in self.loaded and not lad:
                continue
            rows = (50, 68, 95, 145, 175, 210, 235, 290, 340) if lad else thin[k]
            down = sum(np.exp(-((v - b) / (4 if lad else 2.5)) ** 2 / 2) for b in rows)
            z += (np.abs(u - c) < self.pitch * 0.38) * (70000 if lad else self.band * strength[k]) * down
        out = ~((u > 40) & (u < w - 40) & (v > 22) & (v < h - 22))
        z[out] = np.maximum(0, 20 + 12 * n[out])
        return np.clip(z, 0, 65535).astype(np.uint16)

    def map(self) -> np.ndarray:
        w = working(self.pixels())
        assert not ops.bands_look_dark(w)
        return w.darkness(False)


@pytest.mark.parametrize("m", [
    Membrane(), Membrane(lanes=12, ladder=11, slant=-0.06, seed=2), Membrane(lanes=9, pitch=70, slant=0, band=700, seed=3),
    # an empty strip as wide as a lane and a half on one side: the ladder must not be the one left out
    Membrane(before=85, seed=4), Membrane(ladder=10, before=85, seed=5), Membrane(after=85, seed=6),
    # loaded in pairs
    Membrane(lanes=13, loaded=(1, 2, 5, 6, 9, 10, 12), seed=7)], ids=lambda m: f"seed {m.seed}")
def test_lanes_on_a_membrane(m):
    dark = m.map()
    for count in (None, m.lanes):
        f = detect.lanes_in_all([dark], count)
        assert right(f, m.centers), f"{f.centers} for {m.centers}"


def test_more_lanes_than_show_go_where_the_membrane_has_room():
    m = Membrane(lanes=13, loaded=(1, 2, 5, 6, 9, 10, 11), seed=8)
    f = detect.lanes_in_all([m.map()], 13)
    assert right(f, m.centers), f.centers


def test_two_channels_are_at_least_as_good_as_the_better_one():
    clear, faint = Membrane(seed=9), Membrane(band=60, seed=10)   # in the second only the ladder shows
    a, b = clear.map(), faint.map()
    assert not detect.lanes_in_all([b]).centers   # nothing to go by: it says so
    for maps in ([a, b], [b, a]):
        for count in (None, 11):
            assert right(detect.lanes_in_all(maps, count), clear.centers)


# ---------------------------------------------------------------------------------------------------- a two-channel scan


def channel(ladder, sample, bands, specks, lanes=13, pitch=60, h=400) -> np.ndarray:
    """A darkness map of lanes `pitch` px apart, lane 1 the ladder. ladder and sample: band strength; bands: how many bands a
    sample lane has; specks: dust dots between the lanes, and one big blot."""
    w = pitch * (lanes + 1)
    px = (lcg(7, w * h, 1_664_525, 1_013_904_223, 32) >> np.uint32(8)).astype(np.float32).reshape(h, w) / (1 << 24) * 0.006
    y, x = np.arange(h), np.arange(w)
    for l in range(1, lanes + 1):
        a = ladder if l == 1 else sample
        rows = range(40, h - 20, 40) if l == 1 else [60 + i * (h - 100) // max(1, bands) for i in range(bands)]
        down = a * 0.25 + a * sum(np.exp(-((y - r) / 4) ** 2 / 2) for r in rows)   # (a quarter: the lane's smear)
        px += (down[:, None] * (np.abs(x - pitch * l) < pitch * 0.38)[None, :]).astype(np.float32)
    if specks:
        for cx, cy, r in ((90, 200, 3), (150, 80, 2), (330, 300, 3), (510, 150, 2), (630, 330, 14), (750, 220, 3)):
            px[(x[None, :] - cx) ** 2 + (y[:, None] - cy) ** 2 <= r * r] = 0.9
    return px


@pytest.fixture(scope="module")
def c700():
    return channel(0.9, 0.03, 1, True)


@pytest.fixture(scope="module")
def c800():
    return channel(0.3, 0.25, 6, False)


THIRTEEN = [60.0 * i for i in range(1, 14)]


def test_both_channels_together_find_every_lane(c700, c800):
    assert len(detect.lanes(c700).centers) != 13   # what went wrong before: the ladder drowns the faint lanes
    check(detect.lanes_in_all([c700, c800]), THIRTEEN, "both channels", 5)
    check(detect.lanes_in_all([c700, c800], 13), THIRTEEN, "both channels, 13 asked for", 5)
    check(detect.lanes_in_all([c800]), THIRTEEN, "the 800 channel alone", 5)


def test_a_faint_empty_lane_in_the_middle_is_still_a_lane(c800):
    m = c800.copy()
    m[:, 335:386] = 0.002   # lane 6 left empty
    check(detect.lanes_in_all([m]), THIRTEEN, "an empty lane 6", 5)


def test_maps_of_another_width_are_refused(c700):
    assert not detect.lanes_in_all([c700, channel(1, 1, 2, False, lanes=5)]).centers
    assert not detect.lanes_in_all([]).centers


# ---------------------------------------------------------------------------------------------------- the crop, the project


def scan(lanes: int) -> WorkingImage:
    """Dark lanes 50 px apart, the first at column 50, each with three bands."""
    w, h = 50 * (lanes + 1), 260
    y, x = np.mgrid[0:h, 0:w]
    v = 52000 + (x * 7 + y * 13) % 9 * 60.0
    down = sum(np.exp(-((y - r) / 4) ** 2 / 2) for r in (60, 130, 200))
    v -= 36000 * down * (np.abs((x + 25) % 50 - 25) < 17) * (x > 25) * (x < w - 25)
    return working(np.maximum(0, v).astype(np.uint16))


def find(w, crop=None, count=None):
    p = GelProject()
    p.crop = crop
    return ops.find_lanes(p, lambda k: w, count)


def test_only_the_lanes_inside_the_crop_are_found():
    s = scan(12)
    assert len(find(s).centers) == 12
    crop = PixelRect(175, 0, 475, 260)   # lanes 4 to 9
    check(find(s, crop), [200, 250, 300, 350, 400, 450], "in the crop", 4)
    # a number typed is the number in the crop
    six = find(s, crop, 6).centers
    assert len(six) == 6 and all(175 < c < 475 for c in six)
    # more than the crop has room for
    assert not find(s, PixelRect(175, 0, 275, 260), 12).centers


def test_a_crop_of_rows_only_changes_nothing():
    s = scan(8)
    assert find(s, PixelRect(0, 110, 450, 150)) == find(s)


def test_side_by_side_a_gels_own_columns_count():
    s = scan(10)
    p = GelProject()
    p.strips = [GelStrip(image="b.tif")]
    p.strips[0].left, p.strips[0].right = 125, 375
    ops.set_arrangement(p, "side_by_side")
    fit = ops.find_lanes(p, lambda k: s, gel=1)
    assert len(fit.centers) == 5 and abs(fit.centers[0] - 150) < 4
    assert len(ops.find_lanes(p, lambda k: s).centers) == 10   # the other gel isn't cropped


def test_auto_dividers_looks_at_the_other_channel_and_as_the_picture_looks():
    clear, faint = Membrane(seed=9), Membrane(band=60, seed=10)
    a, b = working(clear.pixels()), working(faint.pixels())
    p = GelProject(image="b.tif")
    p.strips = [GelStrip(image="a.tif")]
    assert p.display.bands_dark   # though the picture is bright on dark: the picture decides
    assert not ops.auto_dividers(p, b, None).centers and not p.lanes.dividers   # alone it shows nothing, and nothing changes
    fit = ops.auto_dividers(p, b, None, others=lambda k: a)
    assert right(fit, clear.centers) and len(p.lanes.dividers) == 10 and len(p.lanes.centers) == 11
    p.strips[0].shift = 5   # it no longer sits pixel for pixel on the lanes gel
    assert not ops.auto_dividers(p, b, None, others=lambda k: a).centers


def test_bright_lanes_stored_as_floats():
    x, y = np.arange(840), np.arange(200)
    band = np.min([np.abs(y - r) for r in (50, 100, 150)], axis=0) < 5
    v = np.full((200, 840), 300, dtype=np.float32)
    v[:, ((x + 22) % 60 < 44) & (x >= 38) & (x < 802)] = np.where(band, 9000, 600)[:, None]
    w = working(v)
    fit = find(w)
    check(fit, THIRTEEN, "bright", 5)
    assert len(detect.bands(w.darkness(ops.bands_look_dark(w)), fit.centers[0], fit.width)) == 3


def test_a_wide_scan_stays_quick():
    import time
    m = Membrane().map()
    big = np.tile(m.repeat(5, axis=0).repeat(5, axis=1), (2, 1))[:3000]   # about 12 million pixels
    t = time.perf_counter()
    assert len(detect.lanes_in_all([big, big]).centers) == 11
    assert time.perf_counter() - t < 20


def test_snapping_stays_inside_the_rows_the_figure_shows():
    m = signal_map(120, 200, [(60, 0, [(80, 200), (100, 200)])], 20, 0, sigma=3)
    assert detect.snap_band(m, 60, 88, 40) == 80
    assert detect.snap_band(m, 60, 88, 40, rows=(85, 200)) == 100
    assert detect.snap_band(m, 60, 88, 40, rows=(105, 200)) is None
