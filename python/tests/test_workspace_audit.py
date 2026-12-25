"""The workspace and the panels: every gel shows its own pixels, typing is a step of its own whatever command follows, notes go with what
they describe, and the ladder panel follows the project."""
import io
import json

import numpy as np
import pytest
import tifffile
from PIL import Image

from PySide6.QtCore import QPoint, Qt
from PySide6.QtGui import QColor

from bench import Bench, figure, scan, settle
from test_app import app, close, show   # noqa: F401 (fixture)
from test_overlay_app import scan700, scan800

from gelscribe.app import settings
from gelscribe.app.main import Controller
from gelscribe.app.new_scans import ADJUST_KEY
from gelscribe.app.workspace import Workspace, display_key
from gelscribe.core import ladders, links, ops
from gelscribe.core.model import BandAnnotation, BandBox, ChannelLevels, DisplaySettings, LadderBand, PixelRect, format_size
from gelscribe.core.package import GelPackage
from gelscribe.core.scheme import LabelScheme

K = Qt.Key


@pytest.fixture(autouse=True)
def fresh_settings(app):
    settings().clear()
    yield
    settings().clear()


@pytest.fixture
def bench(app):
    made = []

    def make(*figures):
        made.append(Bench(app, *figures))
        return made[-1]
    yield make
    for b in made:
        b.close()


def workspace(*figures) -> Workspace:
    ws = Workspace(figures[0])
    for f in figures[1:]:
        ws.add_figure(f, as_new=False)
    ws.select_figure(1)
    ws.undo.clear()
    return ws


def shown(ws) -> bytes:
    """The pixels of the picture on view."""
    img = ws.gel_layers()[0][1]
    return bytes(img.constBits())


def linked_channels() -> GelPackage:
    pkg = GelPackage.create(scan700(), "S_700.png")
    pkg.add_strip(scan800(), "S_800.png")
    pkg.project.strict, pkg.project.strips[0].strict = True, False
    links.set_same_scan(pkg, 1, (None,))
    return pkg


# ---------------------------------------------------------------------------------------------------- the right gel's pixels


def test_a_gel_view_in_another_figure_shows_that_figures_gel(app):
    ws = workspace(figure(1, 2), figure(3, 4))
    ws.show_gel(1)
    first = shown(ws)
    ws.select_figure(2)
    ws.show_gel(1)
    alone = workspace(figure(3, 4))
    alone.show_gel(1)
    assert shown(ws) == shown(alone) != first


def test_when_a_gel_is_removed_the_next_one_brings_its_own_picture_and_statistics(app):
    ws = workspace(figure(1, 2, 3))
    ws.show_gel(1)
    gone, stats = shown(ws), ws.gel_stats
    ws.remove_active_gel()   # the old gel 3 takes its number
    assert ws.active_strip == 1 and ws.project.strips[0].image == "g3.png"
    fresh = workspace(figure(1, 3))
    fresh.show_gel(1)
    assert shown(ws) == shown(fresh) != gone
    assert np.array_equal(ws.gel_stats.counts, fresh.gel_stats.counts) and not np.array_equal(ws.gel_stats.counts, stats.counts)


def test_two_gels_from_one_file_each_keep_their_own_turn_and_brightness(app):
    pkg = figure(1, 2)
    twin = pkg.project.copy().strips[0]
    twin.uid = "twin"
    twin.turn, twin.strict, twin.display = 2, False, DisplaySettings(invert=True)
    pkg.project.strips.append(twin)
    ws = workspace(pkg)
    views = lambda: [bytes(ws._strip(k, "qview").constBits()) for k in (1, 2)]   # noqa: E731
    one, two = views()
    assert len(one) == len(two) and one != two
    ws.choose_gel(2)
    assert ws.active_strip == 2 and ws.active_display.invert   # the twin, not the first gel with that file
    ws.refresh_caches()
    assert views() == [one, two]


# ---------------------------------------------------------------------------------------------------- typing and figure commands


def two() -> Workspace:
    """Two figures of one gel, titled "Blot a" and "Blot b", with four lanes labeled a|a|a|a and b|b|b|b."""
    figs = []
    for name, seed in (("a", 1), ("b", 2)):
        f = figure(seed)
        ops.apply_quick_labels(f.project, "|".join([name] * 4))
        f.project.title = f"Blot {name}"
        figs.append(f)
    return workspace(*figs)


def typing(ws, text):
    ws.quick_labels = text
    ws.quick_labels_typed()


def labels(ws, n):
    return ws.figures.figures[n - 1].rows[0].labels[:2]


def test_deleting_a_figure_while_typing_in_it_leaves_the_other_alone(app, tmp_path):
    ws = two()
    typing(ws, "x|y")
    ws.delete_figure()
    assert ws.figure_count == 1 and ws.project.title == "Blot b" and ws._gesture_start is None
    ws.set_title("New title")
    ws.undo.undo()
    assert ws.project.title == "Blot b" and ws.project.image == "g2.png" and ws.has_image
    ws.save_to(tmp_path / "a.gelscribe")   # it can be saved
    ws.undo.undo()   # the figure comes back with what was typed
    assert ws.figure_count == 2 and labels(ws, 1) == ["x", "y"]
    ws.undo.undo()   # and the typing is a step of its own
    assert ws.figure_count == 2 and labels(ws, 1) == ["a", "a"] and ws.project.image == "g1.png"


@pytest.mark.parametrize("paste", [False, True])
def test_a_figure_added_or_pasted_while_typing_is_saved_with_its_scan(app, tmp_path, paste):
    assert workspace(figure(5)).copy_figure(whole=True)
    ws = two()
    typing(ws, "x|y")
    ws.paste_figure() if paste else ws.add_figure(figure(5))
    assert ws.figure_count == 3 and ws.project.image == "g5.png" and ws._gesture_start is None
    ws.set_title("C")
    ws.undo.undo()
    saved = ws.figures
    assert [f.image for f in saved.figures] == ["g1.png", "g2.png", "g5.png"] and saved.images["g5.png"] == scan(5)
    ws.save_to(tmp_path / "a.gelscribe")
    assert labels(ws, 1) == ["x", "y"]
    ws.undo.undo()
    assert ws.figure_count == 2 and labels(ws, 1) == ["x", "y"]
    ws.undo.undo()
    assert ws.figure_count == 2 and labels(ws, 1) == ["a", "a"]


@pytest.mark.parametrize("command", ["duplicate", "move", "rename"])
def test_the_other_figure_commands_close_the_typing_first(app, command):
    ws = two()
    typing(ws, "x|y")
    {"duplicate": ws.duplicate_figure, "move": lambda: ws.move_figure(1, 2), "rename": lambda: ws.rename_figure(2, "Other")}[command]()
    assert ws._gesture_start is None
    ids, before = list(ws.figure_ids), [f.dumps() for f in ws.figures.figures]
    ws.set_title("Z")
    ws.undo.undo()
    assert [f.dumps() for f in ws.figures.figures] == before and ws.figure_ids == ids
    ws.undo.undo(), ws.undo.undo()
    assert ws.figures.names == ["Blot a", "Blot b"] and labels(ws, 1) == ["a", "a"]


def test_undo_while_typing_takes_back_the_typing_only(app):
    ws = two()
    ws.set_title("Before")
    typing(ws, "x|y")
    ws.undo.undo()
    assert ws.project.title == "Before" and labels(ws, 1) == ["a", "a"]
    ws.undo.redo()
    assert ws.project.title == "Before" and labels(ws, 1) == ["x", "y"]
    ws.undo.undo(), ws.undo.undo()
    assert ws.project.title == "Blot a" and labels(ws, 1) == ["a", "a"]


def test_a_name_left_as_it_is_renames_nothing(app):
    ws = two()
    assert ws.figure_name(2) == "Blot b"
    ws.rename_figure(2, "Blot b")
    assert not ws.undo.canUndo() and ws.figures.figures[1].figure_name is None and ws.current_figure == 1
    ws.rename_figure(2, "Mine")
    assert ws.figure_name(2) == "Mine" and ws.current_figure == 1
    ws.undo.undo()
    assert ws.figure_name(2) == "Blot b"


# ---------------------------------------------------------------------------------------------------- the settings


def test_a_gel_that_was_rotated_turns_with_its_marks(app):
    settings().setValue(ADJUST_KEY, True)
    ws = workspace(GelPackage.create(scan(1), "g1.png"))
    ws.set_strict(False), ws.set_rotation(3), ws.set_strict(True)   # the angle is kept, not applied

    def marks(p):
        ops.set_dividers(p, [72, 120, 168], 240, 160)
        ops.add_tick(p, 40, 50, lane=1, gel_center_x=120)
    ws.edit("marks", marks)
    assert ws.project.strict and ws.project.rotate_deg == 3
    want = ws.project.copy()
    ops.set_strict(want, False, 240, 160)   # as the switch does it
    assert want.lanes.dividers != ws.project.lanes.dividers
    ws.add_gel(scan(2), "b.png")
    assert not ws.project.strict and ws.project.rotate_deg == 3 and ws.project.strips[0].strict is False
    assert ws.project.lanes.dividers == want.lanes.dividers   # the dividers turned with the picture
    assert [b.y for b in ws.project.ladder.bands] == [b.y for b in want.ladder.bands]


def test_a_pasted_figure_comes_in_as_it_is(app):
    settings().setValue(ADJUST_KEY, True)
    made = figure(5, 6)
    made.project.strict = made.project.strips[0].strict = True
    assert workspace(made).copy_figure(whole=True)
    ws = workspace(figure(1))
    ws.paste_figure()
    assert ws.current_figure == 2 and ws.project.strict and ws.project.strips[0].strict
    empty = Workspace()
    empty.paste_figure()
    assert empty.project.strict and empty.project.strips[0].strict
    ws.add_figure(made)   # a figure made now (from a zip, say) still follows the setting
    assert not ws.project.strict and ws.project.strips[0].strict is False


# ---------------------------------------------------------------------------------------------------- what is shown and said


def test_a_tool_leaves_nothing_selected_that_its_canvas_does_not_show(app):
    ws = workspace(figure(1, 2))
    for tool, selection, then, stays in [("ladder", ("tick", 0), "select", True), ("select", ("tick", 0), "measure", False),
                                         ("names", ("name", 0), "ladder", False), ("lanes", ("divider", 0), "measure", True),
                                         ("measure", ("divider", 0), "crop", False)]:
        ws.set_tool(tool)
        ws.selection = selection
        ws.set_tool(then)
        assert (ws.selection is not None) == stays, (tool, then)


def test_notes_go_with_what_they_describe(app):
    ws = workspace(figure(1, 2), figure(3))

    def find():
        ws.clear_dividers()
        ws.find_lanes(4)
        assert ws.lane_find_note.startswith("Found 4 lanes")
    find()
    ws.undo.undo()
    assert ws.lane_find_note is None   # undone
    find()
    ws.clear_dividers()
    assert ws.lane_find_note is None   # no such lanes any more
    find()
    ws.choose_gel(1)
    assert ws.lane_find_note is None   # another gel
    ws.choose_gel(None)
    find()
    ws.select_figure(2)
    assert ws.lane_find_note is None and ws.last_error is None and ws.ladder_find_note is None   # another figure


def test_the_link_note_goes_once_the_gels_can_turn(app):
    ws = workspace(linked_channels())
    assert ws.project.strict and links.link_groups(ws.project)
    ws.choose_gel(1)
    ws.set_rotation(2)
    assert ws.link_note and ws.project.strips[0].rotate_deg == 0
    ws.set_strict(False, strip=None)
    assert ws.link_note is None
    ws.set_rotation(2)
    assert ws.project.rotate_deg == ws.project.strips[0].rotate_deg == 2 and ws.link_note is None
    before = ws.project.copy()
    ws.set_strict(True, strip=1)   # a rotated linked gel can't keep its pixels
    assert ws.project == before and ws.link_note


def test_export_all_names_the_figures_whose_images_changed(app):
    bad = figure(3, 4)
    bad.project.strips[0].image_sha256 = "0" * 64
    ws = workspace(figure(1), bad)
    said = ws.changed_figure_warnings
    assert len(said) == 1 and said[0].startswith("Figure 2 (Blot): Warning: Gel 2's image (g4.png) has changed"), said
    assert workspace(figure(1)).changed_figure_warnings == []


def test_a_box_in_the_table_is_shown_on_its_own_gel(app):
    pkg = figure(1, 2)
    pkg.project.measure.boxes = [BandBox(rect=PixelRect(40, 40, 60, 50))]
    ws = workspace(pkg)
    ws.show_gel(1)
    ws.select_box(0)
    assert ws.shows_gel and ws.active_strip is None and ws.selection == ("box", 0) and ws.tool == "measure"
    ws.show_figure()
    ws.choose_gel(1)
    ws.select_box(0)
    assert not ws.shows_gel and ws.selection == ("box", 0)   # the figure shows every gel


def test_the_resolution_named_is_the_one_exported_for_a_gel_on_its_own_too(app):
    from gelscribe.core import render
    ws = workspace(figure(1, 2, side_by_side=True))
    whole = ws.native_dpi
    ws.show_gel(1)
    assert ws.native_dpi != whole
    data = ws.export_bytes("png")
    assert abs(Image.open(io.BytesIO(data)).info["dpi"][0] - ws.native_dpi) < 1, render


def test_a_box_with_fractions_is_dragged_by_the_pixels_measured(app):
    pkg = figure(1)
    box = BandBox(rect=PixelRect(40.4, 30.6, 60.4, 42.6), source="found")
    pkg.project.measure.boxes = [box]
    ws = workspace(pkg)
    now = lambda: ws.project.measure.boxes[0]   # noqa: E731
    assert box.pixels == PixelRect(40, 31, 60, 43)
    ws.move_box(0, box, 0.2, 0)   # no whole pixel yet: as it was, still a proposal
    assert now() == box
    ws.move_box(0, box, 5, -3)
    assert now().rect == PixelRect(45, 28, 65, 40) and now().source is None
    ws.resize_box(0, box, "rb", 0, 0.3)
    assert now() == box
    ws.resize_box(0, box, "rb", 4, 2)
    assert now().rect == PixelRect(40, 31, 64, 45)


# ---------------------------------------------------------------------------------------------------- on the canvas, in the window


def test_in_a_gels_own_view_a_drag_moves_nothing(bench):
    b = bench(figure(1, 2, side_by_side=True))
    b.ws.show_gel(1)
    b.canvas.fit()
    before, p = b.ws.project.copy(), b.at(120, 80, gel=1)
    b.down(p), b.move(p + QPoint(0, 30)), b.up(p + QPoint(0, 60))
    assert b.ws.project == before


@pytest.mark.parametrize("side", [True, False])
def test_a_gel_moves_only_once_the_pointer_has_moved_three_points(bench, side):
    b = bench(figure(1, 2, side_by_side=side))
    before, p = b.ws.project.strips[0].shift, b.at(120, 130, gel=1)
    for d, moved in ((2, False), (24, True)):
        to = p + (QPoint(0, d) if side else QPoint(d, 0))
        b.down(p), b.move(to), b.up(to)
        assert (b.ws.project.strips[0].shift != before) == moved and b.ws.active_strip == 1


def test_keys_leave_alone_what_is_not_shown(bench):
    b = bench(figure(1, 2))
    ws = b.ws
    b.tick(70, 60)
    ws.set_tool("measure")
    ws.selection = ("tick", 0)   # from the list, say
    b.key(K.Key_Delete), b.key(K.Key_Down)
    assert [t.y for t in ws.project.ladder.bands] == [60]
    ws.selection = None
    ws.choose_gel(1)
    shift = ws.project.strips[0].shift
    b.key(K.Key_Right)   # with the Measure tool
    assert ws.project.strips[0].shift == shift
    ws.set_tool("select")
    ws.show_gel(1)
    b.key(K.Key_Right)   # in the gel's own view
    assert ws.project.strips[0].shift == shift
    ws.show_figure()
    b.key(K.Key_Right)
    assert ws.project.strips[0].shift != shift


def test_side_by_side_the_tick_editor_is_at_its_own_gel(bench):
    b = bench(figure(1, 2, side_by_side=True))
    b.tick(70, 100, gel=1)
    for own in (False, True):
        if own:
            b.ws.show_gel(1)
        b.canvas.fit()
        settle()
        at = b.canvas.mapFromGlobal(b.canvas.tick_anchor(0)[0])
        left, right = b.at(0, 100, gel=1), b.at(240, 100, gel=1)
        assert left.x() < at.x() < right.x() + 40 and abs(at.y() - left.y()) < 2, own


def test_what_is_typed_in_a_field_goes_to_the_figure_it_was_typed_in(bench):
    from PySide6.QtTest import QTest
    b = bench(figure(1, 2), figure(3, 4))
    ws, fp = b.ws, b.w.inspector.panels["figure"]
    for c in fp.cards.values():
        c.set_open(True)
    ws.set_tab("figure")
    ws.edit("setup", lambda p: setattr(p.strips[0], "shift", 1.2345))
    ws.choose_gel(1)
    settle()
    before = [f.dumps() for f in ws.figures.figures]
    for f in (fp.gels.shift, fp.gels.hex):   # left as they were they take nothing, not even the rounding they show
        f.setFocus()
        ws.select_figure(2), settle(), ws.select_figure(1), ws.choose_gel(1), settle()
    assert [f.dumps() for f in ws.figures.figures] == before
    for f, text in ((fp.gels.shift, "12.5"), (fp.gels.hex, "#FF0000")):
        f.setFocus()
        f.selectAll()
        QTest.keyClicks(f, text)
        ws.select_figure(2), settle(), ws.select_figure(1), ws.choose_gel(1), settle()
    one = ws.figures.figures[0]
    assert one.strips[0].shift == 12.5 and one.separator == "#ff0000"
    assert ws.figures.figures[1].dumps() == before[1]   # figure 2 took nothing


def test_the_gel_switcher_shows_a_gel_that_is_added_and_the_chosen_one(bench):
    b = bench(figure(1, 2))
    sw = b.w.switcher
    assert [t.text() for t, _k in sw.buttons] == ["Figure", "Gel 1  LANES", "Gel 2"]
    b.ws.add_gel(scan(3), "c.png")
    settle()
    assert len(sw.buttons) == 4
    for s in range(4, 13):
        b.ws.add_gel(scan(s % 5), f"c{s}.png")
    b.w.resize(b.w.minimumSizeHint().width(), 700)
    settle()
    assert b.w.width() < 1200   # many gels don't make the window wide
    b.ws.show_gel(b.ws.project.stack_order[-1])
    settle(8)
    last = sw.buttons[-1][0]
    assert last.isChecked() and not last.visibleRegion().isEmpty()


def test_the_lane_tool_comes_back_when_the_gels_go_side_by_side(bench):
    b = bench(figure(1, 2))
    b.ws.show_gel(1)
    settle()
    assert b.ws.lanes_tool_off and not b.w.tool_buttons["lanes"].isEnabled()
    b.ws.set_arrangement("side_by_side")
    settle()
    assert not b.ws.lanes_tool_off and b.w.tool_buttons["lanes"].isEnabled()


def test_an_inspector_that_was_hidden_opens_at_the_card_asked_for(bench):
    from PySide6.QtTest import QTest
    b = bench(figure(1, 2))
    b.ws.inspector_visible = False
    b.ws.view_changed.emit()
    settle()
    assert not b.w.inspector.isVisible()
    b.ws.set_tool("straighten")
    QTest.qWait(150)
    assert b.w.inspector.isVisible() and b.ws.inspector_tab == "figure"
    assert b.w.inspector.panels["figure"].cards["rotate"].is_open
    assert b.w.inspector.scroll.verticalScrollBar().value() > 50


def test_showing_the_column_shows_the_chosen_figure(bench):
    from PySide6.QtTest import QTest
    b = bench(figure(1))
    for _ in range(11):
        b.ws.duplicate_figure()
    b.ws.show_figures(False)
    b.w.resize(1200, 500)
    b.ws.select_figure(12)
    settle()
    b.ws.show_figures(True)
    QTest.qWait(150)
    row = b.w.figures.rows[11]
    assert not row.visibleRegion().isEmpty()


# ---------------------------------------------------------------------------------------------------- the ladder panel


PLUS = next(p for p in ladders.all_presets() if "PageRuler Plus" in p.name)
DNA = next(p for p in ladders.all_presets() if p.unit == "bp")


def with_ticks(gels, rows) -> Workspace:
    ws = workspace(figure(*range(1, gels + 1)))
    ws.edit("no ladder", lambda p: setattr(p, "ladder", None))
    ws.choose_preset(PLUS.id)
    ws.edit("ticks", lambda p: [p.ladder.bands.append(LadderBand(y=y, strip=k)) for y, k in rows])
    return ws


def sizes(ws):
    return [b.size for b in ws.project.ladder.bands]


def test_another_ladder_relabels_the_ticks_as_guesses(app):
    ws = with_ticks(1, [(20, None), (40, None), (60, None), (80, None)])
    ws.assign_top_down(), ws.confirm_ticks()
    ws.set_tick(1, 111)   # typed
    ws.set_tick(2, None, ignore=True)
    before = ws.project.copy()
    ws.choose_preset(DNA.id)
    s = ws.ladder_sizes
    assert ws.project.ladder.unit == "bp" and sizes(ws) == [s[0], s[1], None, s[2]]
    assert [b.auto for b in ws.project.ladder.bands] == [True, True, False, True]
    n = ws.undo.index()
    ws.choose_preset(DNA.id)   # the same one again: nothing, not even a step
    assert ws.undo.index() == n
    ws.undo.undo()
    assert ws.project == before


def test_a_gel_with_its_own_ladder_starts_again_from_the_top(app):
    ws = with_ticks(2, [(20, None), (60, None), (20, 1), (60, 1)])
    ws.choose_gel(1)
    ws.set_own_ladder(True)
    ws.choose_preset(DNA.id)
    s = ws.ladder_sizes
    assert sizes(ws) == [s[0], s[1], s[0], s[1]]


def test_the_panels_ladder_follows_the_project(app):
    ws = with_ticks(1, [])
    ws.choose_preset(DNA.id)
    assert ws.preset.id == DNA.id
    ws.undo.undo()
    assert ws.preset.id == PLUS.id
    ws.undo.redo()
    assert ws.preset.id == DNA.id
    ws.duplicate_figure()   # another figure, with another ladder
    ws.choose_preset(PLUS.id)
    ws.select_figure(1)
    assert ws.preset.id == DNA.id


def test_a_ladder_outside_the_library_has_no_other_ladders_table(app):
    ws = with_ticks(1, [])

    def mine(p):
        p.ladder.name, p.ladder.sizes, p.ladder.system = "House ladder", [90, 40, 10], None
    ws.edit("Ladder", mine)
    assert ws.preset is None and ws.system is None and ws.ladder_sizes == [90, 40, 10]
    before = ws.project.copy()
    ws.choose_system(PLUS.systems[-1].id)
    assert ws.project == before
    ws.edit("Ladder", lambda p: setattr(p.ladder, "name", None))   # a list without a name
    assert ws.preset is None
    ws.add_tick(20, 40)
    assert ws.project.ladder.name is None and sizes(ws) == [90]


def test_edited_sizes_are_their_own_ladder_but_another_gel_systems_list_is_not(app):
    ws = with_ticks(1, [])
    system = PLUS.systems[-1]
    ws.choose_system(system.id)
    ws.set_ladder_sizes(", ".join(map(format_size, system.sizes)))   # Enter without a change
    assert ws.preset.id == PLUS.id
    ws.set_ladder_sizes("250, 99")
    assert ws.project.ladder.name == f"Custom (from {PLUS.display_name})" and ws.preset is None and ws.ladder_sizes == [250, 99]


# ---------------------------------------------------------------------------------------------------- notes in the panels


def test_a_mixed_export_says_which_gels_are_adjusted(app):
    ws = workspace(figure(1, 2, 3))

    def setup(p):
        p.strict, p.strips[0].strict, p.strips[1].strict = True, False, False
        p.display = p.strips[0].display = p.strips[1].display = DisplaySettings()
        p.strips[1].display = DisplaySettings()
    ws.edit("Set", setup)
    assert ws.pixels_kept == "some" and ws.mixed_contrast_note is None   # switched off, but nothing changed in them
    ws.edit("Range", lambda p: setattr(p.strips[0].display, "black", 0.2))
    assert ws.mixed_contrast_note == "Gel 2 is adjusted and can differ in contrast from the gels with Keep original pixels on (Figure tab)."
    ws.edit("Range", lambda p: setattr(p.strips[1].display, "white", 0.7))
    assert ws.mixed_contrast_note.startswith("Gel 2 and Gel 3 are adjusted")
    ws.show_gel(1)   # one gel on its own: nothing to differ from
    assert ws.mixed_contrast_note is None
    ws.show_figure()
    ws.edit("Off", lambda p: setattr(p, "strict", False))
    assert ws.mixed_contrast_note is None


def test_a_new_gel_keeps_its_own_title_unless_one_was_typed(app, tmp_path):
    (tmp_path / "gelB.png").write_bytes(scan(3))
    ws = workspace(GelPackage.create(scan(1), "gelA.png"))
    assert ws.project.title == "gelA" and ws.package_for_new_gel(tmp_path / "gelB.png").project.title == "gelB"
    ws.set_title("Blot 7")
    assert ws.package_for_new_gel(tmp_path / "gelB.png").project.title == "Blot 7"
    ws.edit("Title", lambda p: setattr(p, "title", None))
    assert ws.package_for_new_gel(tmp_path / "gelB.png").project.title is None


def test_the_order_buttons_point_the_way_the_gel_goes(bench):
    b = bench(figure(1, 2))
    gels = b.w.inspector.panels["figure"].gels
    b.ws.set_tab("figure")
    settle()
    assert (gels.up.text(), gels.down.text()) == ("↑", "↓")
    b.ws.set_arrangement("side_by_side")
    settle()
    assert (gels.up.text(), gels.down.text()) == ("←", "→")


@pytest.mark.parametrize("mode", ["DARK", "LIGHT"])
def test_the_guesses_note_can_be_read_in_both_looks(mode):
    from gelscribe.app import theme
    c = getattr(theme, mode)

    def luminance(name):
        q = QColor(c[name])
        f = lambda v: v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4   # noqa: E731
        return 0.2126 * f(q.redF()) + 0.7152 * f(q.greenF()) + 0.0722 * f(q.blueF())
    a, b = luminance("warn"), luminance("panel")
    assert (max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5


def heard(ws) -> list:
    out = []
    ws.said.connect(lambda text, _s, _f: out.append(text))
    return out


def test_names_that_come_along_are_told_of(app):
    ws = workspace(figure(1))
    ws.edit("Names", lambda p: setattr(p, "annotations", [BandAnnotation(y=40, text="Band X"), BandAnnotation(y=80, text="Band Y")]))
    text = ws.scheme_text(False)
    other = workspace(figure(2))
    said = heard(other)
    assert other.paste_scheme(text, False) and said[-1].startswith("2 band names were carried over")
    assert other.paste_scheme(ws.scheme_text(True), True) and said[-1] == "Pasted labels and positions"   # nothing to place
    pkg = GelPackage.create(scan(4), "gelB.png")   # the same in the window of a new gel with these labels
    LabelScheme.loads(text).apply(pkg.project, 240, 160)
    fresh = Workspace(pkg)
    said = heard(fresh)
    fresh.say_what_opened()
    assert said and said[0].startswith("2 band names")
    plain = workspace(figure(3))
    said = heard(plain)
    plain.say_what_opened()
    assert not said


def tiff(pages: int, orientation: int) -> bytes:
    px = np.asarray(Image.open(io.BytesIO(scan(1))))
    buf = io.BytesIO()
    with tifffile.TiffWriter(buf) as t:
        for _ in range(pages):
            t.write(px, photometric="minisblack", contiguous=False, metadata=None, extratags=[(274, "H", 1, orientation, True)])
    return buf.getvalue()


def test_a_turned_or_multi_page_file_is_told_of(app, tmp_path):
    pages, turned = tmp_path / "pages.tif", tmp_path / "turned.tif"
    pages.write_bytes(tiff(3, 1))
    turned.write_bytes(tiff(1, 3))
    ws = workspace(figure(1))
    said = heard(ws)
    ws.add_gels([pages])
    assert said[-1] == "This file holds 3 images (pages). Only the first was read."
    ws.add_gels([pages, turned])
    assert "pages.tif: This file holds 3" in said[-1] and "turned.tif: Shown turned 180°" in said[-1]
    ws.add_figure_from(turned)
    assert said[-1].startswith("Shown turned 180°")


def test_an_overlay_of_dark_bands_says_it_is_inverted_and_stays_so(app):
    ws = workspace(figure(1, 2))
    said = heard(ws)
    k = ws.add_overlay(None, 1)
    assert said and "inverted" in said[-1]
    red = lambda: ws.project.strips[k - 1].display.channels.red   # noqa: E731
    ws.contrast_channel = "red"
    ws.change_contrast(lambda d: setattr(d, "black", 0.1))
    assert red() == ChannelLevels(0.1, ws.contrast_display.white, True)
    assert ws.histogram_display.invert != ws.contrast_display.invert
    ws.contrast_channel = "all"

    def both(d):
        d.black, d.white = 0.2, 0.9
    ws.change_contrast(both)
    assert red() == ChannelLevels(0.2, 0.9, True)
    plain = ws.project.copy().strips[k - 1].display
    inverted = display_key(plain)
    plain.channels.red.invert = False
    assert display_key(plain) != inverted


def test_a_field_left_as_it_was_changes_nothing(bench):
    """Clicking into a field and out again: no undo step, no rounding, and a guessed size stays a guess until Enter."""
    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QAbstractSpinBox, QLineEdit
    b = bench(figure(1, 2))
    ws = b.ws

    def setup(p):
        p.strips[0].shift, p.strips[0].scale = 1.2345, 1.02345
        ops.set_label_angle(p, 33.333)
        p.ladder.bands = [LadderBand(y=40, size=250, auto=True), LadderBand(y=60, ignore=True)]
        p.annotations = [BandAnnotation(y=80, text="Band A")]
        p.measure.boxes = [BandBox(rect=PixelRect(40, 95, 60, 117), name="x")]
        p.style.text_sizes["name.0"] = 7.3
    ws.edit("setup", setup)
    ws.add_row("groups")
    ws.choose_gel(1)
    for c in b.w.inspector.panels["figure"].cards.values():
        c.set_open(True)
    before, steps, seen = ws.project.copy(), b.steps, 0
    for tab in ("labels", "ladder", "names", "measure", "figure", "export"):
        ws.set_tab(tab)
        settle()
        panel = b.w.inspector.panels[tab]
        spins = panel.findChildren(QAbstractSpinBox)
        for f in spins + [f for f in panel.findChildren(QLineEdit) if f.parent() not in spins]:
            if f.isVisible() and f.isEnabled():
                f.setFocus()
                b.canvas.setFocus()
                settle(1)
                seen += 1
                assert ws.project == before and b.steps == steps, (tab, f.toolTip() or f.text())
    assert seen > 25
    ws.set_tab("ladder")
    settle()
    f = b.w.inspector.panels["ladder"]._tick_fields[0][1]
    f.setFocus()
    QTest.keyClick(f, K.Key_Return)
    assert ws.project.ladder.bands[0].size == 250 and not ws.project.ladder.bands[0].auto
    f.selectAll()
    QTest.keyClicks(f, "7O")
    b.canvas.setFocus()
    assert ws.project.ladder.bands[0].size == 250 and f.text() == "250"


# ---------------------------------------------------------------------------------------------------- no stray windows


def test_nothing_comes_up_as_a_window_of_its_own(app, bench):
    """A widget shown before it is in a layout, or kept after it is taken out of one, is a window for a moment: it flashes, and takes the
    keyboard from the window or closes the editor over the canvas."""
    from PySide6.QtCore import QEvent, QObject
    from PySide6.QtWidgets import QWidget
    from gelscribe.app.editors import Popup
    from gelscribe.app.window import MainWindow
    stray = []

    class Watch(QObject):
        def eventFilter(self, o, e):
            if e.type() == QEvent.Type.Show and isinstance(o, QWidget) and o.isWindow() and not isinstance(o, (MainWindow, Popup)):
                stray.append(f"{type(o).__name__} {getattr(o, 'text', lambda: '')()}")
            return False
    watch = Watch()
    app.installEventFilter(watch)
    try:
        pkg = figure(1, 2, 3)
        pkg.project.annotations = [BandAnnotation(y=80, text="Band A")]
        pkg.project.measure.boxes = [BandBox(rect=PixelRect(40, 95, 60, 117), source="found")]
        b = bench(pkg, figure(4))
        ws = b.ws
        fp = b.w.inspector.panels["figure"]
        for c in fp.cards.values():
            c.set_open(True)
        for tab in ("labels", "ladder", "names", "measure", "figure", "export"):
            ws.set_tab(tab)
            settle()
            ws.choose_gel(1), settle(), ws.choose_gel(None), settle()
            ws.add_name(60, "Band B"), ws.delete_name(1), settle()
            b.tick(70, 50), ws.delete_tick(0), settle()
            ws.add_row("groups"), ws.delete_row(len(ws.project.rows) - 1), settle()
            ws.add_gel(scan(4), "more.png"), settle(), ws.remove_active_gel(), settle()
            ws.add_box_on_gel(None, 96, 106), ws.delete_box(0), settle()
            ws.set_arrangement("side_by_side"), settle(), ws.set_arrangement("top_to_bottom"), settle()
            ws.select_figure(2), settle(), ws.duplicate_figure(), settle(), ws.delete_figure(), settle(), ws.select_figure(1), settle()
    finally:
        app.removeEventFilter(watch)
    assert not stray
    assert b.w.isActiveWindow()


def test_an_image_that_is_too_big_says_so_when_the_project_opens(app, monkeypatch):
    pkg = figure(1)
    monkeypatch.setattr("gelscribe.core.image.MAX_PIXELS", 1000)
    ws = Workspace(pkg)
    assert "megapixel" in ws.main_problem, ws.main_problem
