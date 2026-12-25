"""What is typed in an editor over the canvas is kept, a drag can be given up, side by side a press never takes another gel's mark,
and undo works across figures."""
import pytest

from PySide6.QtCore import QEvent, QPoint, Qt
from PySide6.QtWidgets import QApplication

from bench import Bench, figure, scan, settle   # noqa: F401
from test_app import app   # noqa: F401 (fixture)

from gelscribe.app.editors import parse_band_size
from gelscribe.core.model import BandAnnotation, BandBox, LadderBand, LaneDivider, PixelRect

K = Qt.Key


@pytest.fixture
def bench(app):
    made = []

    def make(*figures):
        made.append(Bench(app, *figures))
        return made[-1]
    yield make
    for b in made:
        b.close()


def labels(b):
    return b.ws.project.rows[0].labels


# ---------------------------------------------------------------------------------------------------- what is typed


def test_a_label_is_kept_when_the_next_one_is_clicked(bench):
    b = bench(figure(1))
    b.click(b.label("laneLabel", 0, 1))
    b.write("KO")
    b.editor.close()   # what a click elsewhere does to a popup
    b.click(b.label("laneLabel", 0, 2))
    assert labels(b) == ["KO", "b", "c", "d"] and b.editor.field.text() == "b"
    b.editor.close()   # nothing typed in the second: no step
    settle()
    assert b.steps == 1
    b.ws.undo.undo()
    assert labels(b)[0] == "a"


def test_esc_drops_it(bench):
    b = bench(figure(1))
    b.click(b.label("title"))
    b.write("Other")
    from PySide6.QtTest import QTest
    QTest.keyClick(b.editor.field, K.Key_Escape)
    assert b.ws.project.title == "Blot" and b.steps == 0 and b.editor is None


def test_a_new_name_is_one_step_with_its_text_and_marker(bench):
    b = bench(figure(1))
    before = b.ws.project.copy()
    b.ws.set_tool("names")
    b.click(b.at(100, 60))
    assert len(b.ws.project.annotations) == 1
    b.write("Band A")
    b.editor._marker("bracket")
    b.editor.close()
    b.click(b.at(100, 130))   # elsewhere on the gel: another new name, left empty
    b.editor.close()
    b.ws.set_tool("select")
    settle()
    assert [(a.text, a.marker) for a in b.ws.project.annotations] == [("Band A", "bracket")]   # the empty one went
    assert b.steps == 1 and b.ws.recent_names == ["Band A"]
    b.ws.undo.undo()
    assert b.ws.project == before


@pytest.mark.parametrize("how", ["esc", "delete", "elsewhere"])
def test_a_new_name_without_text_leaves_nothing(bench, how):
    b = bench(figure(1))
    before = b.ws.project.copy()
    b.ws.set_tool("names")
    b.click(b.at(100, 60))
    if how != "elsewhere":
        b.write("half typ")
    if how == "delete":
        b.editor._instead(b.w.editors.open.on_delete) if hasattr(b.editor, "on_delete") else b.editor.finish(keeping=False)
    else:   # another window comes forward
        b.editor.finish(keeping=how == "elsewhere")
    settle()
    assert b.ws.project == before and b.steps == 0 and b.ws.selection is None and not b.ws.adding_name


def test_a_guessed_size_stays_a_guess_unless_it_is_changed_or_confirmed(bench):
    b = bench(figure(1))
    ws = b.ws
    band = lambda: ws.project.ladder.bands[0]   # noqa: E731
    ws.set_tool("ladder")
    b.click(b.at(48, 40))
    assert band().auto
    b.editor.close()
    assert band().auto
    b.click(b.at(48, band().y))
    b.write("7O")   # not a number
    b.editor.close()
    assert band().size == 250 and band().auto
    b.click(b.at(48, band().y))
    b.write("130 kDa")
    ws.set_tool("measure")
    settle()
    if b.editor is not None:   # a tool key can't be pressed past a popup, but the command can
        b.editor.close()
    assert band().size == 130 and not band().auto
    ws.set_tool("ladder")
    b.click(b.at(48, 100))
    b.editor.finish(confirmed=True)   # Enter
    assert not ws.project.ladder.bands[-1].auto


def test_it_goes_to_the_figure_it_was_typed_in(bench):
    b = bench(figure(1), figure(2))
    ws = b.ws
    b.tick(70, 40)
    b.click(b.at(48, 40))
    b.write("55")
    ws.select_figure(2)
    settle()
    assert ws.figures.figures[0].ladder.bands[0].size == 55 and b.editor is None
    assert ws.current_figure == 2 and not ws.project.ladder.bands
    ws.select_figure(1)
    settle()
    b.click(b.label("title"))
    b.write("First")
    ws.undo.undo()   # takes back what is being typed, not the step before it too
    assert ws.project.title == "Blot" and ws.project.ladder.bands[0].size == 55
    ws.undo.redo()
    assert ws.project.title == "First"


def test_saving_takes_it(bench, tmp_path):
    b = bench(figure(1))
    b.click(b.label("title"))
    b.write("Typed")
    b.ws.folder = tmp_path / "a.gelscribe"
    b.w.save()
    assert '"Typed"' in (tmp_path / "a.gelscribe" / "project.json").read_text() and not b.ws.dirty


def test_a_size_makes_a_skipped_tick_a_band_again(bench):
    b = bench(figure(1))
    b.ws.edit("setup", lambda p: setattr(p.ladder, "bands", [LadderBand(y=40, ignore=True)]))
    band = lambda: b.ws.project.ladder.bands[0]   # noqa: E731
    b.ws.set_tick(0, None)
    assert band().ignore
    b.ws.set_tick(0, 70)
    assert not band().ignore and band().size == 70
    b.ws.set_tick(0, 70, ignore=True)
    assert band().ignore and band().size is None


@pytest.mark.parametrize("text,unit,size", [
    ("70 kDa", "kDa", 70), ("70kd", "kDa", 70), (" 70 ", "kDa", 70), ("66.5", "kDa", 66.5), ("66,5", "kDa", 66.5), ("0,250", "kDa", 0.25),
    ("1,000", "bp", 1000), ("1,000 bp", "bp", 1000), ("10,000", "bp", 10000), ("1,500.5", "bp", 1500.5), ("1.5 kb", "bp", 1500),
    ("1500 bp", "kb", 1.5), ("1,500", "kb", 1.5), ("7O", "kDa", None), ("abc", "kDa", None), ("0", "kDa", None), ("-5", "kDa", None),
    ("kDa", "kDa", None), ("inf", "kDa", None), ("1e3", "bp", None), ("1.000,5", "bp", None), ("1,00,0", "bp", None)])
def test_a_typed_size_is_read(text, unit, size):
    sizes = {"bp": [100, 500, 1000, 3000, 10000], "kb": [0.25, 1, 3, 10], "kDa": [250, 130, 70, 25, 10]}[unit]
    assert parse_band_size(text, unit, sizes) == size


# ---------------------------------------------------------------------------------------------------- side by side


def test_a_tick_is_taken_only_on_its_own_gel(bench):
    b = bench(figure(1, 2, side_by_side=True))
    ws = b.ws
    b.tick(70, 80, gel=1)
    at = b.at(48, 80, gel=1)
    left = QPoint(b.at(150, 80).x(), at.y())
    b.down(left), b.move(left + QPoint(0, 20)), b.up(left + QPoint(0, 20))
    assert ws.project.ladder.bands[0].y == 80 and ws.selection != ("tick", 0)
    ws.select_figure(1)
    b.down(at), b.move(at + QPoint(0, 20)), b.up(at + QPoint(0, 20))
    assert ws.project.ladder.bands[0].y != 80 and ws.selection == ("tick", 0)
    ws.set_tool("ladder")
    b.click(QPoint(b.at(48, 80).x(), at.y()))   # a tick on the left gel at that height
    if b.editor is not None:
        b.editor.close()
    ticks = ws.project.ladder.bands
    assert len(ticks) == 2 and any(t.strip is None and abs(t.y - 80) < 30 for t in ticks)


def test_a_name_and_a_cropped_divider_are_not_taken_from_the_next_gel(bench):
    pkg = figure(1, 2, side_by_side=True)
    pkg.project.crop = PixelRect(0, 0, 130, 160)   # the left gel's divider at 168 is cut off
    pkg.project.annotations = [BandAnnotation(y=80, text="Band A", side="left", strip=1)]
    b = bench(pkg)
    ws = b.ws
    ws.set_tool("names")
    b.click(QPoint(b.at(3, 80).x(), b.at(3, 80, gel=1).y()))   # on the left gel, at the height of the right one's name: a new one
    assert len(ws.project.annotations) == 2 and ws.project.annotations[-1].strip is None
    b.editor.finish(keeping=False)
    ws.set_tool("lanes")
    b.click(b.at(168, 30))   # over the right gel
    assert ws.active_strip == 1 and len(ws.project.lanes.dividers) == 3   # the left gel's hidden divider wasn't picked up


# ---------------------------------------------------------------------------------------------------- drags given up


KINDS = ["divider", "tick", "name", "unit", "gel", "new box", "move box", "crop", "gel crop"]


@pytest.mark.parametrize("end", ["esc", "tool", "figure", "window"])
@pytest.mark.parametrize("kind", KINDS)
def test_a_drag_given_up_goes_back_and_the_mouse_does_nothing_more(bench, monkeypatch, kind, end):
    pkg = figure(1, 2)
    p = pkg.project
    p.annotations = [BandAnnotation(y=80, text="Band A")]
    p.crop = PixelRect(20, 10, 220, 150)
    p.ladder.bands = [LadderBand(y=50, size=70)]
    if kind == "move box":
        p.measure.boxes = [BandBox(rect=PixelRect(60, 60, 100, 90))]
    b = bench(pkg, figure(3))
    ws = b.ws
    if kind == "gel crop":
        ws.choose_gel(1)
    tool = {"divider": "lanes", "tick": "ladder", "name": "names", "new box": "measure", "move box": "measure", "crop": "crop",
            "gel crop": "crop"}.get(kind, "select")
    ws.set_tool(tool)
    settle()
    start = {"divider": lambda: b.at(120, 100), "tick": lambda: b.at(48, 50), "name": lambda: b.label("annotation", 0),
             "unit": lambda: b.label("ladderUnit"), "gel": lambda: b.at(100, 130, gel=1), "new box": lambda: b.at(80, 75),
             "move box": lambda: b.at(80, 75), "crop": lambda: b.full(220, 80), "gel crop": lambda: b.full(220, 80)}[kind]()
    state = lambda: [f.to_json() if hasattr(f, "to_json") else f.dumps() for f in ws.figures.figures]   # noqa: E731
    before = state()
    b.down(start)
    b.move(start + QPoint(-10, 8))
    there = start + QPoint(-30, 24)
    b.move(there)
    assert ws._gesture_start is not None and ws.project.dumps() != ws._gesture_start.dumps(), "the drag did nothing"
    if end == "esc":
        b.key(K.Key_Escape)
    elif end == "tool":
        ws.set_tool("pan" if ws.tool == "names" else "names")
    elif end == "figure":
        ws.select_figure(2)
    else:   # another window comes forward
        monkeypatch.setattr(b.w, "isActiveWindow", lambda: False)
        QApplication.sendEvent(b.w, QEvent(QEvent.Type.ActivationChange))
    settle()
    assert state() == before, "not put back"
    b.move(there + QPoint(40, 9))
    b.up(there)
    assert state() == before and b.steps == 0 and ws._gesture_start is None, "the drag went on"
    assert b.editor is None


def test_esc_in_the_middle_of_a_drag_keeps_the_tool(bench):
    b = bench(figure(1))
    ws = b.ws
    ws.set_tool("crop")
    b.canvas.fit()
    b.down(b.full(240, 80)), b.move(b.full(200, 80))
    b.key(K.Key_Escape)
    assert ws.tool == "crop" and ws.project.crop is None
    b.up(b.full(200, 80))
    b.key(K.Key_Escape)
    assert ws.tool == "select"


def test_a_straight_line_given_up_turns_nothing(bench):
    b = bench(figure(1))
    ws = b.ws
    ws.set_strict(False)
    n = b.steps
    ws.set_tool("straighten")
    b.canvas.fit()
    b.down(b.full(20, 40)), b.move(b.full(200, 60))
    b.key(K.Key_Escape)
    b.up(b.full(200, 60))
    assert ws.project.rotate_deg == 0 and b.steps == n


@pytest.mark.parametrize("gel", [None, 1])
def test_esc_in_the_crop_tool_puts_the_crop_back(bench, gel):
    pkg = figure(1, 2)
    pkg.project.crop = PixelRect(20, 10, 220, 150)
    b = bench(pkg)
    ws = b.ws
    ws.choose_gel(gel)
    ws.set_tool("crop")
    b.canvas.fit()
    before = ws.project.copy()
    for x in (200, 180):
        r = ws.active_strip_rect or ws.crop
        b.down(b.full(r.x1, 80)), b.move(b.full(x, 80)), b.up(b.full(x, 80))
    dragged = ws.project.copy()
    assert dragged != before
    b.key(K.Key_Escape)
    assert ws.tool == "select" and ws.project == before and ws.undo.undoText() == "Cancel Crop"
    ws.undo.undo()
    assert ws.project == dragged
    ws.set_tool("crop")   # turned in between, the old crop would be of other pixels: it isn't put back
    ws.turn_active(1)
    turned = ws.project.copy()
    ws.cancel_crop()
    assert ws.project == turned


# ---------------------------------------------------------------------------------------------------- undo, and smaller things


def test_undo_and_redo_work_across_figures(bench):
    b = bench(figure(1), figure(2))
    ws = b.ws
    ws.set_title("One")
    ws.select_figure(2)
    ws.set_title("Two")
    ws.select_figure(1)
    for _ in range(3):
        ws.undo.undo()
        assert ws.project.title == "Blot" and ws.current_figure == 2
        ws.undo.undo()
        assert ws.project.title == "Blot" and ws.current_figure == 1
        ws.undo.redo(), ws.undo.redo()
        assert [f.title for f in ws.figures.figures] == ["One", "Two"] and not ws.undo.canRedo()


def test_a_click_on_a_gel_leaves_a_panned_view_where_it_is(bench):
    b = bench(figure(1, 2))
    fitted = b.at(100, 100, gel=1)
    b.ws.set_tool("pan")
    b.canvas.zoom_by(1.5, b.canvas.available().center())
    b.down(fitted), b.move(fitted + QPoint(15, 12)), b.up(fitted + QPoint(15, 12))
    panned = b.at(100, 100, gel=1)
    b.ws.set_tool("select")
    b.click(panned)
    assert b.at(100, 100, gel=1) == panned


def test_a_box_needs_some_of_the_gel(bench):
    b = bench(figure(1))
    ws = b.ws
    ws.set_tool("measure")
    edge = b.at(0, 40)
    b.down(edge - QPoint(1, 0))
    for d in (10, 30, 60):
        b.move(edge + QPoint(-d, d))
    b.up(edge + QPoint(-60, 60))
    assert not ws.project.measure.boxes and ws.selection is None and b.steps == 0
    b.down(edge - QPoint(1, 0))   # out beside the gel and back onto it: a box after all, one step
    b.move(edge + QPoint(-30, 30))
    there = b.at(40, 70)
    b.move(there), b.up(there)
    assert len(ws.project.measure.boxes) == 1 and b.steps == 1
    assert ws.project.measure.boxes[0].rect.width >= 38 and ws.selection == ("box", ws.selected_box())


def test_a_names_outline_fits_the_name_drawn(bench):
    pkg = figure(1)
    pkg.project.annotations = [BandAnnotation(y=40, text="a long band name here"), BandAnnotation(y=106, text="X")]
    b = bench(pkg)
    long, short = b.canvas.name_outline(0), b.canvas.name_outline(1)
    assert long.width() > 3 * short.width()
    for i, r in enumerate((long, short)):
        assert r.contains(b.label("annotation", i).toPointF())


def test_the_line_between_gels_is_shown_as_it_exports(bench):
    pkg = figure(1, 2)
    pkg.project.separator, pkg.project.separator_width = "#ff0000", 6
    b = bench(pkg)
    for strict in (True, False):   # a gray figure takes the color's gray
        b.ws.set_strict(strict, strip=None)
        b.ws.set_strict(strict, strip=1)
        r, g, _b = b.ws.line_rgb
        assert (abs(r - g) < 5) == strict


def test_negative_signals_name_the_switch(bench):
    pkg = figure(1)
    pkg.project.measure.boxes = [BandBox(rect=PixelRect(x - 16, 95, x + 16, 117)) for x in (48, 96, 144)]
    b = bench(pkg)
    assert not any("negative" in w for w in b.ws.measure_warnings)
    b.ws.set_bands_dark(False)
    settle()
    assert all(m.signal < 0 for m in b.ws.measurements)
    assert len([w for w in b.ws.measure_warnings if "negative" in w and "Bands are dark on light" in w]) == 1


@pytest.mark.parametrize("stacked", [False, True])
def test_boxes_on_leaning_lanes_have_their_own_lane(bench, stacked):
    pkg = figure(1, 2) if stacked else figure(1)
    p = pkg.project
    p.lanes.dividers = [LaneDivider(x, x + 45, 80) for x in (10, 50, 90, 130, 170)]
    p.lanes.outer_lanes = False
    p.sync_lane_centers(240, 160)
    p.measure.boxes = [BandBox(rect=PixelRect(x + 32.5, 138, x + 48.5, 150)) for x in (30, 70, 110, 150)]
    b = bench(pkg)
    assert [m.lane for m in b.ws.measurements] == [1, 2, 3, 4]
