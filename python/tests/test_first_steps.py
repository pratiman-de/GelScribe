"""What a new user meets first: the example, the order of the tabs, groups made by dragging across lanes, and Suggest Angle (the Mac's
FirstStepsTests and SuggestAppTests)."""
import io
from pathlib import Path

import pytest
from PIL import Image
from PySide6.QtCore import QPoint, Qt
from PySide6.QtTest import QTest

from bench import Bench, close, figure, scan, settle, show
from test_app import app   # noqa: F401 (a fixture)

from gelscribe.app import example, settings
from gelscribe.app.main import Controller
from gelscribe.app.inspector import TABS
from gelscribe.app.workspace import TOOLS
from gelscribe.core import labels as ql
from gelscribe.core import ops
from gelscribe.core.model import LadderBand, Lanes
from gelscribe.core.package import GelPackage

FINAL = Path(__file__).resolve().parents[2]
BLOT = FINAL / "docs" / "example-blot.png"


@pytest.fixture
def bench(app):
    made = []

    def make(*figures):
        made.append(Bench(app, *figures))
        return made[-1]
    yield make
    for b in made:
        b.close()


def example_with(change=lambda p: None):
    pkg = example.package()
    change(pkg.project)
    return pkg


def spans(b):
    return [["lanes"] if r.type == "lanes" else [f"{g.text} {g.first}-{g.last}" for g in r.groups] for r in b.ws.project.rows]


def over(b, lane, up):
    """Above a lane: `up` view points over the gel."""
    g = b.canvas.gel_view()
    x = b.canvas.px_view(b.ws.lane_columns()[lane - 1], 0).x()
    return QPoint(round(x), round(g.top() - up))


def drag(b, start, end):
    b.down(start)
    for k in range(1, 6):
        b.move(QPoint(round(start.x() + (end.x() - start.x()) * k / 5), round(start.y() + (end.y() - start.y()) * k / 5)))
    b.up(end)


# ---------------------------------------------------------------------------------------------------- the example

def test_the_project_that_comes_with_the_app_is_a_finished_figure():
    p = example.package().project
    assert p.lane_count == 12 and p.title == "Protein X" and [a.text for a in p.annotations] == ["Protein X"] and not p.strict
    assert ql.shorthand(p) == "µM: |0{L|P}|10{L|P}|25{L|P}|50{L|P}|100{L|P}|200{P}"
    assert [b.size for b in p.ladder.bands] == [140, 115, 80, 70, 50, 40, 30, 25, 15, 10] and not any(b.auto for b in p.ladder.bands)


def test_it_is_the_same_one_as_in_the_mac_app():
    mac = FINAL / "mac" / "Resources" / "Example.gelscribe"
    if not mac.exists():
        pytest.skip("no Mac app beside this one")
    ours = Path(example.__file__).parent / "resources" / "Example.gelscribe"

    def files(d):
        return {f.relative_to(d).as_posix(): f.read_bytes() for f in d.rglob("*") if f.is_file() and f.name != ".DS_Store"}
    assert files(ours) == files(mac)


def test_try_an_example_fills_the_empty_window(app):
    settings().clear()
    w = show(Controller(app))
    try:
        w._example()
        settle()
        ws = w.ws
        assert ws.has_image and (ws.tool, ws.inspector_tab) == ("select", "figure") and ws.undo.undoText() == "Open Example"
        assert ws.project.to_json() == example.package().project.to_json()
        assert ws.folder is None   # untitled: the app's own copy is only read
    finally:
        close(w)


# ---------------------------------------------------------------------------------------------------- the order

def test_the_tabs_and_tools_follow_the_work():
    assert [t[1] for t in TABS] == ["Figure", "Lanes", "Ladder", "Names", "Measure", "Export"]
    assert [t[0] for t in TOOLS] == ["select", "straighten", "crop", "lanes", "ladder", "names", "measure", "pan"]


def test_a_new_figure_starts_with_its_image_and_a_pasted_one_with_its_labels(bench):
    ws = bench(example.package()).ws
    ws.add_figure(GelPackage.create(scan(3), "new.png"))
    assert (ws.tool, ws.inspector_tab) == ("select", "figure")
    ws.add_figure(example.package(), as_new=False)
    assert ws.inspector_tab == "labels"


# ---------------------------------------------------------------------------------------------------- groups by dragging

def test_a_drag_across_lanes_asks_for_a_group_over_them(bench):
    b = bench(example.package())
    drag(b, b.label("laneLabel", 0, 2), over(b, 5, 12))   # over the labels that are there
    assert b.editor is not None and b.canvas.group_lanes == (2, 5)
    b.write(" Control ")
    QTest.keyClick(b.editor.field, Qt.Key.Key_Return)
    settle()
    assert spans(b)[-1] == ["Control 2-5"] and b.canvas.group_lanes is None and b.steps == 1
    assert "Control{0{L|P}|10{L|P}}" in ql.shorthand(b.ws.project)
    b.ws.set_tool("lanes")   # the next one goes in the same row, dragged from right to left with the Lane tool
    drag(b, over(b, 12, 60), over(b, 6, 60))
    b.write("Treated")
    QTest.keyClick(b.editor.field, Qt.Key.Key_Return)
    settle()
    assert spans(b)[-1] == ["Control 2-5", "Treated 6-12"] and len(b.ws.project.lanes.dividers) == 11


@pytest.mark.parametrize("text, key", [("x", Qt.Key.Key_Escape), ("  ", Qt.Key.Key_Return)])
def test_esc_and_no_text_make_nothing(bench, text, key):
    b = bench(example.package())
    before = spans(b)
    drag(b, over(b, 3, 14), over(b, 6, 14))
    b.write(text)
    QTest.keyClick(b.editor.field, key)
    settle()
    assert spans(b) == before and b.steps == 0 and b.editor is None and b.canvas.group_lanes is None


def test_a_click_still_edits_a_label_and_a_shaky_one_too(bench):
    b = bench(example.package())
    at = b.label("laneLabel", 0, 3)
    for end in (at, at + QPoint(4, 1)):
        drag(b, at, end)
        assert b.editor is not None and b.editor.field.toPlainText() == "P"
        QTest.keyClick(b.editor.field, Qt.Key.Key_Escape)
        settle()
    drag(b, over(b, 1, 14), over(b, 1, 14) + QPoint(4, 0))   # on nothing, inside one lane
    assert b.editor is None and b.steps == 0


def test_without_lanes_there_is_nothing_to_group(bench):
    def bare(p):
        p.rows, p.lanes = [], Lanes()
    b = bench(example_with(bare))
    g = b.canvas.gel_view()
    drag(b, QPoint(round(g.left() + 100), round(g.top() - 15)), QPoint(round(g.left() + 300), round(g.top() - 15)))
    assert b.editor is None and b.ws.project.rows == [] and b.steps == 0


def test_the_warning_is_only_for_labels_that_dont_fit(bench):
    b = bench(example_with(lambda p: setattr(p, "rows", [])))
    b.ws.edit("t", lambda p: ops.place_group(p, "0", 2, 3))
    assert b.ws.labels_that_dont_fit is None   # the lanes after a group need no label
    b.ws.edit("t", lambda p: ops.apply_quick_labels(p, "a|b|c"))
    assert b.ws.labels_that_dont_fit == 3


# ---------------------------------------------------------------------------------------------------- Suggest Angle

def blot(turned=0.0) -> GelPackage:
    im = Image.open(BLOT).convert("L")
    if turned:
        im = im.rotate(turned, Image.Resampling.BICUBIC, expand=True, fillcolor=225)
    buf = io.BytesIO()
    im.save(buf, "PNG")
    pkg = GelPackage.create(buf.getvalue(), "blot.png")
    pkg.project.strict = False
    return pkg


def test_the_tilt_is_suggested_and_applied_only_when_asked(bench):
    ws = bench(blot()).ws
    ws.suggest_angle()
    turn = ws.angle_guess.turn
    assert abs(turn - 2.4) <= 0.3 and ws.project.rotate_deg == 0 and ws.undo.index() == 0
    ws.apply_suggested_angle()
    assert ws.project.rotate_deg == pytest.approx(turn) and ws.angle_guess is None and ws.undo.index() == 1
    ws.suggest_angle()
    assert abs(ws.angle_guess.turn or 0) <= 0.2


@pytest.mark.parametrize("turned", [-20, -10, 10, 20])
def test_a_gel_turned_a_lot_is_levelled_too(bench, turned):
    ws = bench(blot(turned)).ws
    ws.suggest_angle()
    assert abs(ws.angle_guess.turn - (2.4 - turned)) <= 0.5


def test_a_gel_that_keeps_its_pixels_is_asked_about_first(bench, monkeypatch):
    pkg = blot()
    pkg.project.strict = True
    b = bench(pkg)
    asked = []
    b.ws.ask_straighten.disconnect()
    b.ws.ask_straighten.connect(asked.append)
    b.ws.suggest_angle()
    b.ws.apply_suggested_angle()
    assert len(asked) == 1 and b.ws.project.rotate_deg == 0 and b.steps == 0


def test_a_corrected_size_moves_the_guesses_in_one_step(bench):
    pkg = figure(1)
    pkg.project.ladder.bands = [LadderBand(y=y, size=s, auto=True) for y, s in ((20, 250), (40, 130), (70, 70), (110, 25))]
    b = bench(pkg)
    ws = b.ws
    ws.set_tick(0, 130)
    assert [x.size for x in ws.project.ladder.bands][0] == 130 and b.steps == 1
    rest = [x.size for x in ws.project.ladder.bands][1:]
    assert all(s is None or s < 130 for s in rest)
    ws.undo.undo()
    assert [x.size for x in ws.project.ladder.bands] == [250, 130, 70, 25]
