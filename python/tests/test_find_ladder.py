"""Find Bands: ticking every band of the ladder's lane and guessing the sizes (mirrors AutoLadderTests.swift)."""
import copy
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from gelscribe import cli
from gelscribe.core import ops
from gelscribe.core.model import GelProject
from test_app import app, gel   # noqa: F401 (fixtures)

YS = [80, 140, 220, 320, 450]
SIZES = [100, 70, 50, 35, 25]


def dark(bands, width=300, height=600):
    """A signal map with Gaussian bands: bands are (lane centre x, row y, strength 0 to 255)."""
    px = np.zeros((height, width), dtype=np.float32)
    for cx, cy, a in bands:
        for y in range(max(0, cy - 15), min(height - 1, cy + 15) + 1):
            g = np.float32(a * np.exp(-((y - cy) ** 2) / (2 * 16)))
            px[y, max(0, cx - 22):min(width - 1, cx + 22) + 1] += g
    return px


def project():
    p = GelProject()
    p.lanes.centers = [50, 150, 250]
    p.lanes.width = 60
    return p


def ladder_map():
    return dark([(50, y, 200) for y in YS] + [(150, 300, 250), (250, 100, 250)])


def find(p, lane=1, sizes=SIZES, rows=(0, 600), strip=None):
    return ops.find_ladder_bands(p, ladder_map(), strip, lane, sizes, rows, 150)


def test_ticks_every_band_of_the_lane_and_guesses_the_sizes():
    p = project()
    r = find(p)
    assert r == ops.FoundLadder(lane=1, found=5, added=5, assigned=True)
    b = p.ladder.bands
    assert [x.y for x in b] == pytest.approx(YS, abs=1)   # the bands of lane 1 only
    assert [x.size for x in b] == SIZES
    assert all(x.auto for x in b)   # every size is a guess until confirmed
    assert p.ladder.lane == 1 and p.ladder.side == "left"


def test_a_second_run_adds_nothing_and_confirmed_sizes_stay():
    p = project()
    find(p)
    once = copy.deepcopy(p)
    again = find(p)
    assert again.added == 0 and not again.assigned
    assert p == once

    # the user confirms one size and deletes a tick: finding again brings the tick back without a size, and re-assigns nothing
    p.ladder.bands[0].size = 130
    p.ladder.bands[0].auto = False
    del p.ladder.bands[2]
    third = find(p, lane=3)
    assert third == ops.FoundLadder(lane=1, found=5, added=1, assigned=False)   # the ladder keeps its lane
    assert [x.size for x in p.ladder.bands] == [130, 70, None, 35, 25]
    assert "already confirmed" in third.summary(5)


def test_only_bands_the_figure_shows_and_only_a_lane_that_exists():
    p = project()
    r = find(p, sizes=[100, 70, 50], rows=(100, 400))
    assert r.found == 3
    assert [x.y for x in p.ladder.bands] == pytest.approx([140, 220, 320], abs=1)
    q = project()
    assert find(q, lane=4, sizes=[]) is None
    assert q == project()
    assert find(GelProject(), sizes=[]) is None


def test_more_bands_than_sizes_leaves_the_extra_unsized():
    p = project()
    r = find(p, sizes=[100, 70, 50])
    assert r.found == 5 and r.assigned
    assert [x.size for x in p.ladder.bands] == [100, 70, 50, None, None]
    assert r.summary(3) == "Found 5 bands in lane 1."


def test_the_summary_words():
    assert ops.FoundLadder(2, 0, 0, False).summary(5) == "No bands found in lane 2."
    assert ops.FoundLadder(1, 1, 1, True).summary(5) == "Found 1 band in lane 1."
    assert ops.FoundLadder(1, 5, 2, True).summary(5) == "Found 5 bands in lane 1, 2 new."


def test_the_command_line(tmp_path, capsys):
    h, w = 420, 600
    yy, xx = np.mgrid[0:h, 0:w]
    img = np.full((h, w), 235.0)
    for y in (60, 140, 270):
        img -= 170 * np.exp(-((yy - y) / 4.0) ** 2 / 2) * (np.abs(xx - 60) < 24)
    for cx in (130, 200, 270):
        img -= 190 * np.exp(-((yy - 180) / 4.0) ** 2 / 2) * (np.abs(xx - cx) < 24)
    path = tmp_path / "blot.png"
    Image.fromarray(np.clip(img, 0, 255).round().astype(np.uint8)).save(path)

    def run(*args):
        code = cli.main([str(a) for a in args])
        out, err = capsys.readouterr()
        return code, out, err
    folder = Path(run("new", path)[1].strip())
    code, _, err = run("edit", folder, "--find-ladder", 1)   # no lanes yet
    assert code != 0 and "there is no lane 1 on that gel yet" in err
    assert run("edit", folder, "--auto-lanes", 4)[0] == 0
    code, _, err = run("edit", folder, "--find-ladder", "x")
    assert code != 0 and "--find-ladder wants a lane number, e.g. --find-ladder 1" in err
    code, out, err = run("edit", folder, "--preset", "thermo-pageruler-prestained", "--find-ladder", 1)
    assert code == 0
    assert "Found 3 bands in lane 1." in err and "The sizes are guesses: check them." in err
    l = GelProject.loads((folder / "project.json").read_text(encoding="utf-8")).ladder
    assert [round(b.y) for b in l.bands] == [60, 140, 270]
    assert all(b.auto and b.size is not None for b in l.bands)


def test_the_window_finds_bands_in_one_undo_step(app, gel):
    from gelscribe.app.main import Controller
    from gelscribe.core.package import GelPackage
    from test_app import close, place_lanes, settle, show
    w = show(Controller(app), GelPackage.create_from(gel))
    try:
        ws = w.ws
        ws.find_ladder_bands(1)
        assert "no lane 1 yet" in ws.ladder_find_note   # no lanes yet
        place_lanes(w)
        panel = w.inspector.panels["ladder"]
        panel.refresh()
        assert panel.find_lane.count() == ws.project.lane_count and not panel.find_lane.isHidden()
        assert panel.find_button.toolTip().startswith("Ticks every band it finds in the ladder's lane")
        ws.find_ladder_bands(1)
        assert ws.ladder_find_note.startswith("Found ")
        n = len(ws.project.ladder.bands)
        assert n > 0 and all(b.auto for b in ws.project.ladder.bands)
        assert ws.ladder_find_lane(3) == 1   # the ladder has ticks now, so it keeps its lane
        panel.refresh()
        assert panel.find_lane.isHidden() and panel.find_lane_text.text() == "in lane 1"
        assert panel.find_note.text() == ws.ladder_find_note
        ws.undo.undo()
        assert ws.project.ladder is None or not ws.project.ladder.bands
    finally:
        close(w)


# A real ladder's rows and sizes: the fourth band (70) is a coloured reference band that can scan very faint.
ROWS10 = [262, 315, 418, 455, 549, 612, 692, 744, 887, 999]
SIZES10 = [140, 115, 80, 70, 50, 40, 30, 25, 15, 10]


def test_the_spacing_shows_which_band_is_missing():
    without70 = [y for y in ROWS10 if y != 455]
    # the faint band is there: it is ticked, and a stray faint peak elsewhere is not
    assert ops.missing_band(without70, [455, 500, 830], SIZES10) == ([455], [])
    # it isn't there at all: its size is left out, so the sizes below it stay on their own bands
    assert ops.missing_band(without70, [], SIZES10) == ([], [3])
    # nothing is missing, or the bands simply stop before the list does: the plain top-down guess stands
    assert ops.missing_band(ROWS10, [500], SIZES10) is None
    assert ops.missing_band(ROWS10[:7], [], SIZES10) is None
    assert ops.missing_band([100, 200, 300], [150], SIZES10) is None   # too few bands to judge


def test_a_faint_ladder_band_is_ticked_and_the_sizes_stay_right():
    p = project()
    m = dark([(50, y, 14 if y == 455 else 200) for y in ROWS10], height=1100)   # the 70 band at 7 % of the others
    r = ops.find_ladder_bands(p, m, None, 1, SIZES10, (0, 1100), 150)
    assert (r.found, r.added, r.assigned, r.faint, r.skipped) == (10, 10, True, [455], [])
    assert [b.y for b in p.ladder.bands] == ROWS10
    assert [b.size for b in p.ladder.bands] == SIZES10
    assert r.summary(10) == "Found 10 bands in lane 1. One is faint (row 455), ticked because the spacing fits a band there."

    # too faint to find at all: nine ticks, and 70 is skipped instead of shifting every size below it
    q = project()
    gone = dark([(50, y, 200) for y in ROWS10 if y != 455], height=1100)
    s = ops.find_ladder_bands(q, gone, None, 1, SIZES10, (0, 1100), 150)
    assert (s.found, s.faint, s.skipped) == (9, [], [70])
    assert [b.size for b in q.ladder.bands] == [140, 115, 80, 50, 40, 30, 25, 15, 10]
    assert s.summary(10) == "Found 9 bands in lane 1. No band was found for 70, so the sizes skip it."
