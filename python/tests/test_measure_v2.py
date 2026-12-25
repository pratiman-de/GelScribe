"""Measuring as the Mac app does it since boxes may lie between pixels: the same cases as the box and measure tests in
DetectFixTests.swift and AuditKitTests.swift. Every picture is made in code."""
import io
import math
import struct

import numpy as np
import pytest
import tifffile

from gelscribe.core import ops
from gelscribe.core.image import SourceImage, WorkingImage, rotated
from gelscribe.core.model import BandBox, GelProject, GelStrip, LaneDivider, Lanes, Measurements, PixelRect, ValueScale
from gelscribe.core.ops import BoxMeasurement


def rect(x0, y0, x1, y1) -> PixelRect:
    return PixelRect(float(x0), float(y0), float(x1), float(y1))


def tiff(px, **options) -> bytes:
    out = io.BytesIO()
    tifffile.imwrite(out, px, **{"photometric": "minisblack", **options})
    return out.getvalue()


def block(value, background=60000, **options) -> bytes:
    """A 16-bit gray picture, 300 x 200: background with one flat block of value, columns 100 to 140, rows 80 to 100."""
    px = np.full((200, 300), background, dtype=np.uint16)
    px[80:100, 100:140] = value
    return tiff(px, **options)


def gray8(w, h, value) -> bytes:
    y, x = np.mgrid[0:h, 0:w].astype(np.float64)
    return tiff(np.floor(np.clip(value(x, y), 0, 255) + 0.5).astype(np.uint8))


# ---------------------------------------------------------------------------------------------------- boxes and rotations


def turned(steps) -> PixelRect:
    p = GelProject(image="gel.png", strict=False)
    ops.add_box(p, rect(795, 287, 845, 313), None, width=900, height=600)
    for d in steps:
        ops.set_rotation(p, d, 900, 600)
    return p.measure.boxes[0].rect


def test_a_box_stays_on_its_band_however_many_steps_the_rotation_takes():
    once = turned([3])
    for steps in ([0.1 * i for i in range(1, 31)], [0.05 * i for i in range(1, 61)]):
        r = turned(steps)
        assert abs(r.x0 - once.x0) < 0.1 and abs(r.y0 - once.y0) < 0.1
        assert abs(r.width - 50) < 0.01 and abs(r.height - 26) < 0.01
    # where the band really goes: the point (820, 300) turned by 3 degrees about the middle of the picture
    t, cx, cy = math.radians(3), 449.5, 299.5
    assert abs((once.y0 + once.y1 - 1) / 2 - (-math.sin(t) * (819.5 - cx) + math.cos(t) * (299.5 - cy) + cy)) < 0.01
    # there and back again
    back = turned([1.3, 2.7, -4, 0])
    assert all(abs(a - b) < 0.02 for a, b in zip(back.to_json(), (795, 287, 845, 313)))


def test_a_box_with_fractions_is_measured_on_whole_pixels_with_its_own_size():
    p = GelProject(image="a.tif")
    w = WorkingImage(SourceImage(block(40000)), p)
    for d, x0 in ((0, 90), (0.4, 90), (0.6, 91), (-0.5, 90)):
        m = ops.measure(rect(90 + d, 70 + d, 150 + d, 110 + d), w, True, p.measure)
        assert m.rect == rect(x0, x0 - 20, x0 + 60, x0 + 20) and m.area == 2400 and m.signal == 800 * 20000, d
    # the table keeps whole numbers, the file the fractions
    p.measure.boxes = [BandBox(rect(90.4, 70.4, 150.4, 110.4), name="a")]
    assert ops.measurements_csv(ops.measure_all(p, lambda _: w), p).split("\n")[1].startswith("a,,,,90,70,150,110,2400,")
    assert GelProject.loads(p.dumps()).measure == p.measure


def test_a_box_is_as_large_wherever_it_lies():
    assert BandBox(rect(-0.5, -1.5, 9.5, 8.5)).pixels == rect(0, -1, 10, 9)   # a half goes up, below zero too
    assert BandBox(rect(0.5, 1.5, 10.5, 11.5)).pixels == rect(1, 2, 11, 12)


def test_a_name_with_a_windows_line_break_stays_one_cell():
    row = BoxMeasurement("a\r\nb", None, None, rect(0, 0, 1, 1), 1, 1.0, 1.0, 0.0, 0)
    assert '\n"a\r\nb",,,,0,0,1,1,' in ops.measurements_csv([row], GelProject(image="x"))
    row.name = '5"\u0301'   # a quote with an accent on it is still a quote to a reader of the table
    assert '\n"5""\u0301",,' in ops.measurements_csv([row], GelProject(image="x"))


# ---------------------------------------------------------------------------------------------------- the file's own values


def gray_profile(gamma: float) -> bytes:
    """A small ICC profile for gray with a plain gamma."""
    def desc(text):
        raw = text.encode() + b"\0"
        return b"desc\0\0\0\0" + struct.pack(">I", len(raw)) + raw + bytes(4 + 4 + 2 + 1 + 67)
    white = b"XYZ \0\0\0\0" + struct.pack(">3i", 63190, 65536, 54061)
    curve = b"curv\0\0\0\0" + struct.pack(">IH", 1, round(gamma * 256))
    tags, body, at = [(b"desc", desc("gray")), (b"cprt", b"text\0\0\0\0none\0"), (b"wtpt", white), (b"kTRC", curve)], b"", 128 + 4 + 4 * 12
    table = struct.pack(">I", len(tags))
    for sig, data in tags:
        table += sig + struct.pack(">II", at + len(body), len(data))
        body += data + bytes(-len(data) % 4)
    head = struct.pack(">I4sI4s4s4s", at + len(body), bytes(4), 0x02200000, b"mntr", b"GRAY", b"XYZ ") + struct.pack(">6H", 2020, 1, 1, 0, 0, 0)
    head += b"acsp" + bytes(28) + struct.pack(">3i", 63190, 65536, 54061)
    return head + bytes(128 - len(head)) + table + body


@pytest.mark.parametrize("gamma", [None, 1.0, 2.2])
def test_the_files_own_values_whatever_its_gray_profile(gamma):
    options = {} if gamma is None else {"iccprofile": gray_profile(gamma)}
    src = SourceImage(block(10280, 51400, **options))
    small = [rect(100, 80, 140, 100), rect(100, 100, 120, 140), rect(160, 100, 200, 120)]
    big = [rect(70, 50, 170, 130), rect(70, 70, 150, 170), rect(130, 70, 230, 150)]
    for turn in (0, 1, 2):
        p = GelProject(image="a.tif")
        p.turn = turn
        m = ops.measure(small[turn], WorkingImage(src, p), True, p.measure)
        assert m.mean == 10280 and m.background == 51400 and m.signal == 800 * 41120
        p.strict, p.rotate_deg = False, 2   # rotated: resampled from the same values
        assert abs(ops.measure(big[turn], WorkingImage(src, p), True, p.measure).signal / (800 * 41120) - 1) < 0.002


def test_a_white_is_zero_float_scan_measures_like_the_same_integers():
    v = np.full((48, 64), 40000, dtype=np.float32)
    v[20:28, 20:40] = 8000
    src = SourceImage(tiff(v, photometric="miniswhite"))
    assert src.scale == ValueScale(65535.0, True) and src.counts_from_float
    p = GelProject(image="a.tif")
    m = ops.measure(rect(20, 20, 40, 28), WorkingImage(src, p), True, p.measure)
    assert m.mean == 8000 and m.background == 40000 and m.signal == -160 * 32000   # less stored value is lighter here


# ---------------------------------------------------------------------------------------------------- wedges


def test_a_band_at_a_corner_is_measured_in_full():
    # six equal saturated bands, the first over the bottom left corner pixel
    data = gray8(480, 140, lambda x, y: 220 - 900 * np.exp(-(((x + 10) % 80 - 25) ** 2) / 600 - (y - 128) ** 2 / 200))
    w = WorkingImage(SourceImage(data), GelProject(image="x", strict=False))
    assert not w.padding.any()
    m = ops.measure(rect(0, 100, 60, 140), w, True, Measurements())
    assert m.area == 60 * 40 and m.saturated > 300


def test_a_wedge_is_left_out():
    # a scan rotated by another program, its corners filled with white
    noise = np.random.default_rng(1).uniform(-8, 8, (400, 600))
    y, x = np.mgrid[0:400, 0:600]
    gel = (205 + noise - 150 * np.exp(-((x % 100 - 50.0) ** 2) / 500 - (y - 200.0) ** 2 / 60)) / 255
    t = np.floor(rotated(gel.astype(np.float32), 5, 1.0) * 255 + 0.5).astype(np.uint8)
    wt = WorkingImage(SourceImage(tiff(t)), GelProject(image="x"))
    assert ops.measure(rect(0, 0, 100, 30), wt, True, Measurements()).area < 100 * 30


# ---------------------------------------------------------------------------------------------------- lanes that lean


LEAN = 40.0


def leaning_project() -> GelProject:
    """Six lanes 40 px apart, leaning 40 px over 400 rows."""
    p = GelProject(image="a.png")
    p.lanes = Lanes([LaneDivider(40 + 40.0 * i, 40 + 40.0 * i + LEAN, 30) for i in range(7)], outer_lanes=False)
    p.sync_lane_centers(420, 400)
    return p


def leaning_box(i) -> PixelRect:
    c = math.floor(60 + 40 * i + LEAN * 335 / 400 + 0.5)
    return rect(c - 12, 312 + 6 * i, c + 12, 328 + 6 * i)


def lanes_of_boxes(p, strip=None):
    return [ops.box_lane(p, BandBox(leaning_box(i), strip), 420, 400) for i in range(6)]


def test_a_box_gets_the_lane_at_its_own_row():
    p = leaning_project()
    assert lanes_of_boxes(p) == [1, 2, 3, 4, 5, 6]
    for i in range(6):
        row = 320 + 6 * i
        x, width = ops.lane_columns_at(p, None, 60 + 40 * i + LEAN * row / 400, row, 420, 400)
        assert abs(x - (60 + 40 * i + LEAN * row / 400)) < 0.5 and width == p.lanes.width


def test_a_linked_gel_leans_alike_and_another_gel_runs_straight():
    p = leaning_project()
    p.strips = [GelStrip(image="b.png", same_scan_as="a.png")]
    assert lanes_of_boxes(p, 1) == [1, 2, 3, 4, 5, 6]
    # a gel of its own says nothing of a lean: its lanes are where Auto-align puts them, as before
    p.strips[0].same_scan_as = None
    at = ops.lane_x(p, 3, 1)
    assert ops.box_lane(p, BandBox(rect(at - 5, 330, at + 5, 340), 1), 420, 400) == 3
    assert lanes_of_boxes(p, 1) != [1, 2, 3, 4, 5, 6]


def test_centers_without_dividers_work_as_before():
    p = GelProject(image="a.png")
    p.lanes = Lanes(centers=[60, 100, 140], width=34)
    assert [ops.box_lane(p, BandBox(rect(x - 2, 300, x + 2, 310)), 420, 400) for x in (100, 117, 119, 123)] == [2, 2, None, 3]
    assert ops.lane_columns_at(p, None, 100, 300, 420, 400) == (100, 34)


# ---------------------------------------------------------------------------------------------------- proposed boxes


def recovered(bands, sigma, round_):
    """Bands (row, height) on a background of 1000, round across too or flat; the share of the first band's true signal that the box
    proposed at it measures, and the box."""
    y, x = np.mgrid[0:300, 0:240].astype(np.float64)
    across = np.exp(-(((x - 120) / 12) ** 2) / 2) if round_ else (np.abs(x - 120) <= 22).astype(np.float64)
    each = [across * height * np.exp(-(((y - row) / sigma) ** 2) / 2) for row, height in bands]
    px = np.floor(1000 + sum(each) + 0.5).astype(np.uint16)
    p = GelProject(image="a.tif")
    p.display.bands_dark = False
    w = WorkingImage(SourceImage(tiff(px)), p)
    box = ops.propose_box(w.darkness(False), 120, bands[0][0], (120, 60))
    assert box is not None
    return ops.measure(box, w, False, p.measure).signal / each[0].sum(), box


@pytest.mark.parametrize("sigma", [2.0, 4, 6, 10])
def test_a_proposed_box_holds_the_whole_band(sigma):
    share, box = recovered([(150, 20000)], sigma, True)
    assert 0.98 < share < 1.005, box
    share, box = recovered([(150, 20000)], sigma, False)
    assert 0.99 < share < 1.005, box


@pytest.mark.parametrize("sigma", [3.0, 4])
def test_a_proposed_box_stops_at_the_valley_to_the_next_band(sigma):
    _, box = recovered([(150, 20000), (150 + 5 * sigma, 20000)], sigma, False)
    assert box.y1 <= 150 + 2.5 * sigma + 2 and box.y0 <= 150 - 3 * sigma
    _, box = recovered([(150, 20000), (150 - 5 * sigma, 8000)], sigma, True)
    assert box.y0 >= 150 - 3.2 * sigma and box.y1 >= 150 + 3 * sigma


def test_a_proposed_box_stops_before_a_band_beside_it():
    # no lanes yet: two bands side by side, 60 px apart
    y, x = np.mgrid[0:100, 0:300].astype(np.float64)
    dark = 200 * np.exp(-((y - 50) ** 2) / 32) * (np.exp(-(((x - 120) / 10) ** 2) / 2) + np.exp(-(((x - 180) / 10) ** 2) / 2))
    r = ops.propose_box(dark.astype(np.float32), 120, 50, None)
    assert 80 < r.x0 < 100 and 140 < r.x1 <= 153
