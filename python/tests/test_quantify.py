"""Measuring bands inside boxes: the same cases and numbers as the Mac tests (QuantifyTests.swift), and the command line."""
import io
import json
import math
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from gelscribe import cli
from gelscribe.core import ops
from gelscribe.core.image import SourceImage, WorkingImage, initial_display
from gelscribe.core.model import BandBox, GelProject, GelStrip, Measurements, PixelRect

HEADER = "name,gel,lane,sample,x0,y0,x1,y1,area_px,mean,background,signal,saturated_px,background_method"


def png_bytes(blocks, bands_dark=True) -> bytes:
    """200x120, background 200 (40 for bright bands), with flat blocks of other values: (x0, y0, x1, y1, value)."""
    px = np.full((120, 200), 200 if bands_dark else 40, dtype=np.uint8)
    for x0, y0, x1, y1, v in blocks:
        px[y0:y1, x0:x1] = v
    out = io.BytesIO()
    Image.fromarray(px).save(out, format="PNG")
    return out.getvalue()


def working(blocks, bands_dark=True):
    p = GelProject(image="gel.png")
    p.display.bands_dark = bands_dark
    return p, WorkingImage(SourceImage(png_bytes(blocks, bands_dark)), p)


def rect(x0, y0, x1, y1) -> PixelRect:
    return PixelRect(x0, y0, x1, y1)


def test_the_signal_is_the_sum_over_the_box_of_value_minus_the_border_median():
    p, w = working([(60, 40, 100, 50, 80)])
    tight = ops.measure(rect(60, 40, 100, 50), w, True, p.measure)
    assert tight.area == 400
    assert abs(tight.mean - 80) < 0.01
    assert abs((tight.background or 0) - 200) < 0.01
    assert abs(tight.signal - 400 * 120) < 1
    # a roomier box holds the same band: the extra pixels are background and add nothing
    roomy = ops.measure(rect(50, 35, 110, 55), w, True, p.measure)
    assert roomy.area == 1200
    assert abs(roomy.signal - 400 * 120) < 1
    # an empty box measures nothing
    empty = ops.measure(rect(120, 80, 160, 100), w, True, p.measure)
    assert abs(empty.signal) < 1 and empty.saturated == 0
    # with no background taken off, a dark band is measured from white
    none = ops.measure(rect(60, 40, 100, 50), w, True, Measurements(background="none"))
    assert none.background is None
    assert abs(none.signal - 400 * 175) < 1


def test_above_and_below_reads_a_smeared_lane_right():
    # light bands: the gel at 40, a lane (columns 60 to 100) whose smear is at 70 above the band and 60 below it, the band at 165
    p, w = working([(60, 10, 100, 45, 70), (60, 45, 100, 110, 60), (60, 40, 100, 50, 165)], bands_dark=False)
    s = Measurements(background="above_below")
    box = rect(55, 40, 105, 50)   # a little wider than the lane, as boxes are
    m = ops.measure(box, w, False, s)
    assert abs(m.signal - 400 * (165 - 65)) < 1
    assert abs(m.background - (40 * 65 + 10 * 40) / 50) < 0.01
    # a border all the way round a narrow lane is mostly the clean gel beside it, so the smear counts as band
    narrow = working([(80, 10, 90, 110, 60), (80, 40, 90, 70, 165)], bands_dark=False)[1]
    high, real = rect(78, 40, 92, 70), 300 * (165 - 60)
    assert abs(ops.measure(high, narrow, False, s).signal - real) < 1
    assert abs(ops.measure(high, narrow, False, p.measure).signal - (real + 300 * 20)) < 1
    assert s.method == "mean of 3 px above and below"
    # at the top edge there is only the strip below; a box as high as the gel has none
    top = working([(60, 0, 100, 10, 165)], bands_dark=False)[1]
    assert abs(ops.measure(rect(60, 0, 100, 10), top, False, s).signal - 400 * 125) < 1
    assert ops.measure(rect(60, 0, 100, 120), top, False, s).background is None
    # one bright speck in the strip changes nothing
    speck = working([(60, 40, 100, 50, 165), (70, 38, 71, 39, 255)], bands_dark=False)[1]
    assert abs(ops.measure(rect(60, 40, 100, 50), speck, False, s).signal - 400 * 125) < 1
    # it is kept in the project
    s.boxes = [BandBox(box)]
    assert Measurements.from_json(json.loads(json.dumps(s.to_json()))) == s


def test_a_16_bit_scan_starts_with_its_bands_the_way_round_they_are():
    def bands_dark(background, band):
        a = np.full((60, 80), background, np.uint16)
        a[20:40, 10:70] = band
        out = io.BytesIO()
        Image.fromarray(a).save(out, format="PNG")
        p = GelProject(image="gel.png")
        return initial_display(WorkingImage(SourceImage(out.getvalue()), p)).bands_dark
    assert bands_dark(50000, 9000) is True
    assert bands_dark(9000, 50000) is False
    assert bands_dark(700, 9000) is False
    assert bands_dark(20000, 20000) is True   # one gray says nothing


def test_bright_bands_and_saturation_and_the_edges():
    p, w = working([(60, 40, 100, 50, 255), (10, 10, 20, 20, 140)], bands_dark=False)
    m = ops.measure(rect(60, 40, 100, 50), w, False, p.measure)
    assert abs(m.signal - 400 * 215) < 1
    assert m.saturated == 400   # at the top of the scale: the real signal is unknown
    # a box that runs off the image is measured where it is on it
    off = ops.measure(rect(-20, -20, 20, 20), w, False, p.measure)
    assert off.rect == rect(0, 0, 20, 20) and off.area == 400
    assert abs(off.signal - 100 * 100) < 1
    gone = ops.measure(rect(300, 300, 320, 320), w, False, p.measure)
    assert gone.area == 0 and gone.signal == 0


def test_boxes_are_stored_and_follow_their_gel():
    p = GelProject(image="gel.png")
    assert ops.add_box(p, rect(60.4, 40.2, 99.6, 50), None, " band ", width=200, height=120) is not None
    assert ops.add_box(p, rect(50, 50, 50, 60), None, width=200, height=120) is None   # no width
    assert ops.add_box(p, rect(0, 0, 10, 10), 2, width=200, height=120) is None        # no such gel
    assert p.measure.boxes == [BandBox(rect(60, 40, 100, 50), name=" band ")]
    back = GelProject.loads(p.dumps())
    assert back.measure == p.measure
    assert "measurements" not in GelProject(image="gel.png").dumps()

    q = p.copy()
    ops.flip(q, None, True, 200, 120)
    assert q.measure.boxes[0].rect == rect(100, 40, 140, 50)
    ops.flip(q, None, False, 200, 120)
    assert q.measure.boxes[0].rect == rect(100, 70, 140, 80)
    ops.turn(q, None, 2, 200, 120)
    assert q.measure.boxes[0].rect == rect(60, 40, 100, 50)   # both mirrors are a half turn
    ops.turn(q, None, 1, 200, 120)
    assert q.measure.boxes == []   # a quarter turn takes the ticks and names of the gel, and its boxes


def test_a_box_is_proposed_around_the_band_under_a_click():
    # a soft band centred on (80, 60), sigma 4 down and about 30 px across, in a lane at x 80
    ys = np.arange(120, dtype=np.float64)
    dark = np.zeros((120, 200), dtype=np.float32)
    dark[:, 62:98] = (200 * np.exp(-((ys - 60) ** 2) / 32)).astype(np.float32)[:, None]
    r = ops.propose_box(dark, 84, 63, (80, 60))
    assert r is not None
    assert 40 <= r.y0 <= 47 and 74 <= r.y1 <= 81   # about three times the half-maximum height, centred on the band
    assert 52 <= r.x0 <= 62 and 98 <= r.x1 <= 108
    assert ops.propose_box(dark, 84, 110, (80, 60)) is None   # nothing there
    p = GelProject(image="gel.png")
    p.lanes.centers = [80, 150]
    p.lanes.width = 60
    assert ops.add_box_at_band(p, dark, 84, 63, None, "x") is not None
    assert p.measure.boxes[0].source == "found" and p.measure.boxes[0].rect == r
    assert ops.box_lane(p, p.measure.boxes[0], 200, 120) == 1


def test_the_table_is_plain_csv():
    p, w = working([(60, 40, 100, 50, 80)])
    ops.add_box(p, rect(60, 40, 100, 50), None, 'a, "b"', width=200, height=120)
    rows = ops.measure_all(p, lambda _: w)
    assert len(rows) == 1
    lines = ops.measurements_csv(rows, p).split("\n")
    assert lines.pop() == ""   # ends with a newline
    assert len(lines) == 2
    assert lines[0] == HEADER
    assert lines[1] == '"a, ""b""",,,,60,40,100,50,400,80,200,48000,0,median of a 3 px border'


def test_measurements_load_the_way_the_mac_reads_them():
    p = GelProject(image="gel.png")
    p.measure = Measurements([BandBox(rect(1, 2, 3, 4), None, "a", "found")], "none", 7)
    d = json.loads(p.dumps())
    assert d["measurements"] == {"boxes": [{"box": [1, 2, 3, 4], "name": "a", "source": "found"}], "background": "none", "border": 7}
    assert GelProject.loads(p.dumps()).measure == p.measure
    # a box with no area or on a gel that isn't there is dropped, the border is kept within 1 to 20, an unknown background is the border
    d["measurements"] = {"boxes": [{"box": [1, 2, 3, 4]}, {"box": [5, 5, 5, 9]}, {"box": [1, 2, 3, 4], "strip": 2}],
                         "background": "median", "border": 99}
    q = GelProject.from_json(d)
    assert q.measure == Measurements([BandBox(rect(1, 2, 3, 4))], "border", 20)
    d["measurements"]["border"] = 0
    assert GelProject.from_json(d).measure.border == 1
    d["measurements"] = {"boxes": [{"box": [1, 2, 3]}], "border": "wide"}   # an unreadable box loses the list, as on the Mac
    assert GelProject.from_json(d).measure == Measurements(border=3)
    d["measurements"] = "nothing"
    assert GelProject.from_json(d).measure.is_default
    # the default is left out of the file
    assert "measurements" not in GelProject(image="gel.png").dumps()


def test_boxes_follow_a_gel_that_is_removed_or_moved():
    p = GelProject(image="gel.png")
    p.strips = [GelStrip(image="b.png"), GelStrip(image="c.png")]
    for k in (None, 1, 2):
        ops.add_box(p, rect(10, 10, 20, 20), k, f"g{k}", width=200, height=120)
    ops.remove_strip(p, 1)
    assert [(b.name, b.strip) for b in p.measure.boxes] == [("gNone", None), ("g2", 1)]
    p.strips.append(GelStrip(image="d.png"))
    ops.add_box(p, rect(1, 1, 5, 5), 2, "g3", width=200, height=120)
    ops.reorder(p, [2, 0, 1])   # the gel at the bottom goes to the top and the one with the lanes to the middle
    assert [(b.name, b.strip) for b in p.measure.boxes] == [("gNone", None), ("g2", 2), ("g3", 1)]


def test_a_rotation_carries_a_box_with_the_picture():
    p = GelProject(image="gel.png", strict=False)   # (a Strict gel isn't rotated)
    ops.add_box(p, rect(60, 40, 100, 50), None, width=200, height=120)
    ops.set_rotation(p, 10, 200, 120)
    r = p.measure.boxes[0].rect
    assert (r.width, r.height) == (40, 10)
    t = math.radians(10)
    cx, cy = 99.5, 59.5
    mx, my = 80 - cx, 45 - cy
    assert abs((r.x0 + r.x1) / 2 - (math.cos(t) * mx + math.sin(t) * my + cx)) <= 0.5
    assert abs((r.y0 + r.y1) / 2 - (-math.sin(t) * mx + math.cos(t) * my + cy)) <= 0.5


# ---------------------------------------------------------------------------------------------------- the command line


def run(capsys, *args):
    code = cli.main([str(a) for a in args])
    out, err = capsys.readouterr()
    return code, out, err


@pytest.fixture
def made(tmp_path, capsys):
    path = tmp_path / "gel.png"
    path.write_bytes(png_bytes([(60, 40, 100, 50, 80)]))
    code, out, _ = run(capsys, "new", path)
    assert code == 0
    return Path(out.strip())


def test_the_command_line_measures_boxes(made, tmp_path, capsys):
    code, out, err = run(capsys, "edit", made, "--box", "60,40,100,50:a, \"b\"", "--measurements", "-")
    assert code == 0 and err == ""
    # only the table: no summary line after it
    assert out == HEADER + '\n"a, ""b""",,,,60,40,100,50,400,80,200,48000,0,median of a 3 px border\n'
    assert len(GelProject.loads((made / "project.json").read_text(encoding="utf-8")).measure.boxes) == 1

    # a point finds its own box (marked as found); a point with no band says so and adds nothing
    assert run(capsys, "edit", made, "--clear-boxes")[0] == 0
    code, out, err = run(capsys, "edit", made, "--measure", "80,45:band", "--measure", "20,100", "--box-border", "5")
    assert code == 0 and err == "warning: no band found at 20,100; give it a box with --box\n"
    assert out.startswith("0 lanes")   # the summary line, as the table was not asked for
    p = GelProject.loads((made / "project.json").read_text(encoding="utf-8"))
    assert [b.name for b in p.measure.boxes] == ["band"] and p.measure.boxes[0].source == "found" and p.measure.border == 5

    csv_path = tmp_path / "out.csv"
    code, out, _ = run(capsys, "edit", made, "--box-background", "none", "--measurements", csv_path)
    assert code == 0 and out.startswith("0 lanes")
    lines = csv_path.read_text(encoding="utf-8").split("\n")
    assert lines[0] == HEADER and lines[1].startswith("band,,,,") and lines[1].endswith(",none") and lines[-1] == ""


def test_the_command_line_refuses_what_is_not_a_box(made, capsys):
    before = (made / "project.json").read_bytes()
    code, _, err = run(capsys, "edit", made, "--box", "10,10,10,40")
    assert code == 1 and "--box 10,10,10,40 isn't a box inside the gel (200×120)" in err
    code, _, err = run(capsys, "edit", made, "--box", "1,2,3")
    assert code == 1 and "--box wants X0,Y0,X1,Y1, with a name if you like: --box 600,400,680,430:P1" in err
    code, _, err = run(capsys, "edit", made, "--measure", "5")
    assert code == 1 and "--measure wants a point X,Y, with a name if you like: --measure 640,412:P1" in err
    code, _, err = run(capsys, "edit", made, "--box-background", "median")
    assert code == 1 and "--box-background wants border, above-below or none" in err
    code, _, err = run(capsys, "edit", made, "--box-border", "21")
    assert code == 1 and "--box-border wants a width in pixels, 1 to 20" in err
    assert (made / "project.json").read_bytes() == before
