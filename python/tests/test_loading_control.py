"""The loading control and the sample column: the same cases and numbers as the Mac tests (LoadingControlTests.swift,
ImproveMeasureTests.swift). Each band is divided by the control in its own lane, with no number where that can't be stood by."""
import json

from gelscribe.core import ops
from gelscribe.core.model import BandBox, GelProject, GelStrip, LabelGroup, LabelRow, PixelRect
from gelscribe.core.ops import BoxMeasurement


def figure(n, slope=0.0, names=False):
    """Boxes in lanes 1 to n: a target at row 50 (boxes 0 to n - 1), the control at row 200 + slope a lane (n to 2n - 1)."""
    p, rows = GelProject(image="a.png"), []
    for row, y in enumerate((50.0, 200.0)):
        for lane in range(1, n + 1):
            at = y + (slope * lane if row == 1 else 0)
            r = PixelRect(lane * 50.0, at, lane * 50.0 + 30, at + 20)
            b = BandBox(r, name=("target", "control")[row] if names else None)
            p.measure.boxes.append(b)
            rows.append(BoxMeasurement(b.name, None, lane, r, 600, 0.0, 0.0, lane * 100.0 if row == 0 else 1000 / lane, 0, len(rows)))
    return p, rows


def mark(p, which):
    for i, b in enumerate(p.measure.boxes):
        b.is_loading = i in which


def test_every_band_is_divided_by_the_control_in_its_lane():
    p, rows = figure(4)
    assert ops.normalized(p, rows) == {} and ops.loading_notes(p, rows) == []
    mark(p, ops.loading_row(rows, 5))
    n = ops.normalized(p, rows)
    assert sorted(n) == [0, 1, 2, 3]
    for lane in range(1, 5):
        loading, value = n[lane - 1]
        assert loading == 1000 / lane and abs(value - lane * lane / 10) < 1e-12
    assert ops.loading_notes(p, rows) == []


def test_a_row_is_followed_where_it_slopes_and_a_name_collects_its_own():
    _, rows = figure(8, slope=10)   # 70 rows lower at the far end, more than a band's height
    for i in range(8, 16):
        assert ops.loading_row(rows, i) == set(range(8, 16))
    _, named = figure(3, slope=90, names=True)
    assert ops.loading_row(named, 4) == {3, 4, 5}
    assert ops.loading_row(rows, 99) == {99}   # a box that isn't measured (its gel can't be read) goes alone


def test_a_row_takes_one_box_a_lane_and_stays_on_its_gel():
    _, rows = figure(3)
    near = BoxMeasurement(None, None, 2, PixelRect(100, 206, 130, 226), 600, 0.0, 0.0, 1.0, 0, 6)   # a second band in lane 2, further off
    other = BoxMeasurement(None, 1, 3, PixelRect(150, 200, 180, 220), 600, 0.0, 0.0, 1.0, 0, 7)     # on another gel
    assert ops.loading_row(rows + [near, other], 3) == {3, 4, 5}


def test_no_number_where_the_control_cannot_be_stood_by():
    p, rows = figure(5)
    mark(p, set(range(5, 10)))
    rows[5].signal = -3                    # lane 1: nothing above the background
    rows[6].saturated = 12                 # lane 2: too low, so said, but a number
    p.measure.boxes[7].is_loading = False  # lane 3: not marked, so none
    rows[8].lane = 5                       # lane 4 has none, lane 5 has two
    assert set(ops.normalized(p, rows)) == {1}
    assert ops.loading_notes(p, rows) == [
        "No loading control in lanes 3, 4, so nothing there is normalized.",
        "More than one loading control in lane 5, so nothing there is normalized.",
        "The loading control in lane 1 has no signal above the background, so nothing there is normalized.",
        "The loading control is saturated in lane 2: the normalized values there are too high."]


def test_a_control_on_another_gel_is_said():
    p, rows = figure(2)
    p.strips = [GelStrip(image="other.tif")]
    for i in (2, 3):
        p.measure.boxes[i].strip = rows[i].strip = 1
    mark(p, {2, 3})
    assert len(ops.normalized(p, rows)) == 2
    assert ops.loading_notes(p, rows) == [
        "The loading control is on another gel than some bands: that assumes both gels got the same amount in each lane."]
    p.strips[0].same_scan_as = "a.png"   # the other channel of the same scan is the same membrane
    assert ops.loading_notes(p, rows) == []


def test_the_file_and_the_table_change_only_with_a_control():
    p, rows = figure(2, names=True)
    assert "loading" not in p.dumps() and "loading" not in ops.measurements_csv(rows, p)
    mark(p, {2, 3})
    d = json.loads(p.dumps())
    assert [b.get("loading_control") for b in d["measurements"]["boxes"]] == [None, None, True, True]
    back = GelProject.loads(p.dumps())
    assert [b.is_loading for b in back.measure.boxes] == [False, False, True, True] and back.measure == p.measure
    lines = [",".join(l.split(",")[-3:]) for l in ops.measurements_csv(rows, p).split("\n")[:-1]]
    assert lines == ["loading_control,loading_signal,normalized", ",1000,0.1", ",500,0.4", "yes,,", "yes,,"]
    d["measurements"]["boxes"][2]["loading_control"] = "yes"   # not true or false: not a control, and the boxes stay
    assert [b.is_loading for b in GelProject.from_json(d).measure.boxes] == [False, False, False, True]


# ---------------------------------------------------------------------------------------------------- the sample of a lane


def project(labels, lanes):
    p = GelProject(image="a.png")
    ops.set_dividers(p, [i * 100.0 for i in range(1, lanes)], lanes * 100, 200)
    ops.apply_quick_labels(p, labels)
    return p


def test_a_lanes_labels_are_read_from_the_top_down():
    p = project("Strain, µM: ladder|WT{0{L|P}|10{L|}}|KO{0{L|P}}", 7)
    assert [ops.sample_name(p, n) for n in range(1, 8)] == [
        "ladder", "WT Strain, 0 µM, L", "WT Strain, 0 µM, P", "WT Strain, 10 µM, L", "WT Strain, 10 µM", "KO Strain, 0 µM, L", "KO Strain, 0 µM, P"]
    assert ops.sample_name(p, 0) == "" and ops.sample_name(p, 8) == ""
    assert ops.sample_name(GelProject(image="a.png"), 1) == ""


def test_blank_labels_are_skipped_and_line_breaks_taken_out():
    p = project("a|b|c", 3)
    p.rows[0].labels = ["one\ntwo", "  ", "10⁵ cells"]
    p.rows[0].name = "\n"
    p.rows.append(LabelRow(type="groups", name="min\n(37 °C)", groups=[LabelGroup("", [1]), LabelGroup("5", [2, 3])]))
    assert [ops.sample_name(p, n) for n in (1, 2, 3)] == ["one two", "5 min (37 °C)", "5 min (37 °C), 10⁵ cells"]
    p.rows[1].groups[1].lanes = [2, 4]   # over a lane there isn't: the figure doesn't draw it
    assert ops.sample_name(p, 3) == "10⁵ cells"


def test_the_table_names_the_sample_of_each_box():
    p = project("µM: ladder|0{L|P}", 3)

    def row(lane):
        return BoxMeasurement("a", None, lane, PixelRect(0, 0, 1, 1), 1, 1.0, 1.0, 0.0, 0)
    lines = ops.measurements_csv([row(2), row(None)], p).split("\n")
    assert lines[0].startswith("name,gel,lane,sample,x0,")
    assert lines[1].startswith('a,,2,"0 µM, L",0,0,1,1,') and lines[2].startswith("a,,,,0,0,1,1,")


def test_side_by_side_a_right_gels_box_has_its_own_labels():
    p = GelProject(image="a.png")
    p.strips = [GelStrip(image="b.png")]
    ops.set_arrangement(p, "side_by_side")
    ops.set_dividers(p, [100.0], 200, 100)
    ops.set_dividers(p, [100.0], 200, 100, 1)
    ops.apply_quick_labels(p, "a|b|c|d")
    lane = ops.box_lane(p, BandBox(PixelRect(20, 20, 60, 40), 1), 200, 100)
    assert lane == 3 and ops.sample_name(p, 3) == "c"
