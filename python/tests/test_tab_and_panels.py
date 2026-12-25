"""Tab through the labels on the canvas, the warning for overlapping lane labels, sizes that are still guesses, the figure's width in mm
and the notes in the status bar."""
import re

import pikepdf
import pytest

from PySide6.QtCore import QPoint, Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from bench import Bench, figure, scan, settle
from test_app import app   # noqa: F401 (fixture)
from test_workspace_audit import PLUS, bench, fresh_settings, heard, workspace   # noqa: F401 (fixtures)

from gelscribe.core import layout as layouts
from gelscribe.core import ops
from gelscribe.core.model import BandAnnotation, BandBox, LabelGroup, LadderBand, PixelRect
from gelscribe.core.package import GelPackage

K = Qt.Key


class Tabs(Bench):
    def __init__(self, app, labels: str, *seeds, side_by_side=False, setup=None):
        pkg = figure(*(seeds or (1,)), side_by_side=side_by_side)
        pkg.project.rows = []
        if labels:
            ops.apply_quick_labels(pkg.project, labels)
        if setup:
            setup(pkg.project)
        super().__init__(app, pkg)

    @property
    def p(self):
        return self.ws.project

    @property
    def open(self):
        e = self.editor
        return None if e is None else e.field.text() if callable(e.field.text) else e.field.text

    def tab(self, back=False):
        QTest.keyClick(self.editor.field, K.Key_Backtab if back else K.Key_Tab, Qt.KeyboardModifier.ShiftModifier if back else
                       Qt.KeyboardModifier.NoModifier)
        settle()

    def type(self, text):
        f = self.editor.field
        f.selectAll()
        QTest.keyClick(f, K.Key_Backspace) if not text else QTest.keyClicks(f, text)


@pytest.fixture
def tabs(app):
    made = []

    def make(*a, **k):
        made.append(Tabs(app, *a, **k))
        return made[-1]
    yield make
    for b in made:
        if b.editor is not None:
            b.editor.finish(False)
        b.close()


# ---------------------------------------------------------------------------------------------------- Tab


def test_a_row_is_filled_by_typing_and_tab(tabs):
    b = tabs("a|||d")
    b.click(b.label("laneLabel", 0, 1))
    b.type("KO")
    b.tab()
    assert b.p.rows[0].labels == ["KO", "", "", "d"] and b.open == "" and b.ws.selection[1][1:] == (0, 2)
    b.type("WT")
    b.tab()
    b.tab()   # lane 3 stays empty
    assert b.open == "d" and b.p.rows[0].labels == ["KO", "WT", "", "d"]
    b.tab()   # from the last to the first
    assert b.open == "KO"
    b.tab(back=True)
    assert b.open == "d"
    b.tab(back=True)
    b.type("half")
    QTest.keyClick(b.editor.field, K.Key_Escape)   # Esc: only this one
    assert b.open is None and b.p.rows[0].labels == ["KO", "WT", "", "d"]
    assert b.steps == 2   # one for each label that changed
    b.ws.undo.undo()
    assert b.p.rows[0].labels == ["KO", "", "", "d"]


def test_the_first_label_of_a_figure_without_any_leads_to_the_rest(tabs):
    b = tabs("")
    assert not b.p.rows
    at = b.at(48, 0) - QPoint(0, 12)
    QTest.mouseDClick(b.canvas, Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier, at)
    assert b.open == ""
    b.tab()   # nothing typed: no row is made
    assert b.open == "" and not b.p.rows
    for s in "xyz":
        b.type(s)
        b.tab()
    assert [r.labels for r in b.p.rows] == [["", "x", "y", "z"]] and b.steps == 3


def test_it_stays_in_its_row(tabs):
    def more(p):   # rows from the gel up: lanes, µM, Strain. A second group in the µM row
        p.rows[1].groups += [LabelGroup(text="5", lanes=[4, 4]), LabelGroup(text="", lanes=[1, 1])]
    b = tabs("Strain, µM: ladder|WT{0{L|P}}|KO", setup=more)
    b.click(b.label("groupLabel", 1, 0))
    assert b.open == "0"
    b.type("10")
    b.tab()
    assert b.open == "5" and b.p.rows[1].groups[0].text == "10"
    b.tab()
    assert b.open == ""   # the leftmost, without text
    b.tab()
    assert b.open == "10" and b.p.rows[0].labels == ["ladder", "L", "P", "KO"]
    b.editor.close()
    b.click(b.label("title"))   # the only one of its kind
    assert not b.w.editors.next() and b.open == "Blot"


def test_a_guess_stays_a_guess_unless_something_is_typed(tabs):
    b = tabs("a|b|c|d", setup=lambda p: setattr(p.ladder, "bands", [LadderBand(y=130, size=8, auto=True), LadderBand(y=20, size=250, auto=True),
                                                                      LadderBand(y=60, size=70, auto=True)]))
    low, top, mid = (lambda i: lambda: b.p.ladder.bands[i])(0), (lambda i: lambda: b.p.ladder.bands[i])(1), (lambda i: lambda: b.p.ladder.bands[i])(2)
    b.click(b.at(48, 20))
    assert b.open == "250"
    b.tab()
    assert b.open == "70" and b.ws.selection == ("tick", 2) and top().auto
    b.type("7O")   # not a number: the tick keeps what it has, and Tab goes on
    b.tab()
    assert b.open == "8" and mid().size == 70 and mid().auto
    b.tab()
    assert b.open == "250" and low().auto and b.steps == 0
    b.type("251")
    b.tab()
    assert not top().auto and top().size == 251 and b.steps == 1
    b.editor.finish(confirmed=True)   # Enter
    assert not mid().auto and b.open is None


@pytest.mark.parametrize("side", [False, True])
def test_ticks_go_gel_by_gel(tabs, side):
    b = tabs("a|b|c|d", 1, 2, side_by_side=side,
             setup=lambda p: setattr(p.ladder, "bands", [LadderBand(y=120, size=25), LadderBand(y=60, size=130, strip=1),
                                                         LadderBand(y=40, size=250), LadderBand(y=100, size=70, strip=1)]))
    b.click(b.at(48, 40))
    seen = [b.open]
    for _ in range(4):
        b.tab()
        seen.append(b.open)
    assert seen == ["250", "25", "130", "70", "250"]
    b.editor.close()
    b.ws.show_gel(1)   # that gel on its own: only its ticks
    b.canvas.fit()
    settle()
    b.click(b.at(48, 60, gel=1))
    seen = [b.open]
    for _ in range(2):
        b.tab()
        seen.append(b.open)
    assert seen == ["130", "70", "130"]


def test_side_by_side_the_lanes_run_across_the_gels(tabs):
    b = tabs("a|b|c|d|e||g|h", 1, 2, side_by_side=True)
    b.click(b.label("laneLabel", 0, 4))
    b.tab(), b.tab()
    assert b.open == ""
    b.type("six")
    b.tab()
    assert b.open == "g" and b.p.rows[0].labels == ["a", "b", "c", "d", "e", "six", "g", "h"]


def test_names_go_from_the_top_and_one_left_empty_goes(tabs):
    b = tabs("a|b|c|d", setup=lambda p: setattr(p, "annotations", [BandAnnotation(y=y, text=t) for t, y in
                                                                   (("low", 120), ("top", 30), ("mid", 70))]))
    b.click(b.label("annotation", 1))
    assert b.open == "top"
    b.tab()
    assert b.open == "mid"
    b.type("")
    b.tab()
    assert b.open == "low" and [a.text for a in b.p.annotations] == ["low", "top"]
    b.tab()
    assert b.open == "top" and b.steps == 1
    b.editor.close()
    b.ws.set_tool("names")
    b.click(b.at(100, 50))   # a new one, named and left with Tab: one step
    b.type("new")
    b.tab()
    assert b.open == "low" and [a.text for a in b.p.annotations] == ["low", "top", "new"] and b.steps == 2


def test_the_view_moves_only_for_a_label_out_of_sight(tabs):
    b = tabs("a|b|c|d")
    c = b.canvas
    b.click(b.label("laneLabel", 0, 1))
    fit = c.to_view(0, 0)
    b.tab()
    assert c.to_view(0, 0) == fit
    b.editor.close()
    for _ in range(5):
        c.handle_zoom("in")
    c.pan = c.clamped(QPoint(20000, 20000).toPointF(), c.scale())   # on the top left corner of the figure
    b.click(b.label("laneLabel", 0, 1))
    moved = 0
    for lane in (2, 3, 4):
        was = b.label("laneLabel", 0, lane)
        b.tab()
        now = b.label("laneLabel", 0, lane)
        assert c.rect().contains(now) and now.y() == was.y()   # only the way it has to
        moved += not c.rect().contains(was)
    assert moved


def test_an_editors_text_is_selected(tabs):
    b = tabs("KO|b|c|d")
    b.click(b.label("laneLabel", 0, 1))
    assert b.editor.field.textCursor().selectedText() == "KO"


# ---------------------------------------------------------------------------------------------------- labels over each other


LONG = "|".join(f"Sample {i} mut" for i in range(1, 11))


def lanes(n, gels=1, side=False):
    pkg = figure(*range(1, gels + 1), side_by_side=side)
    p = pkg.project
    p.rows = []
    p.ladder = None
    for g in ([None] + list(range(1, gels)) if side else [None]):
        ops.set_dividers(p, [240 * i / n for i in range(1, n)], 240, 160, gel=g)
    return workspace(pkg)


def quick(ws, text):
    ws.quick_labels = text
    ws.apply_quick_labels()


def test_long_labels_warn_until_they_are_turned(app):
    ws = lanes(10)
    quick(ws, "A|B|C|D|E|F|G|H|I|J")
    assert ws.lane_label_overlap is None
    quick(ws, LONG)
    assert ws.lane_label_overlap == "turn"
    n = ws.undo.index()
    ws.set_label_angle(45)
    assert ws.undo.index() == n + 1 and ws.lane_label_overlap is None
    ws.set_label_angle(0)
    ws.edit("Gel Width", lambda p: setattr(p.style, "gel_width_in", 8))   # room enough
    assert ws.lane_label_overlap is None


def test_where_turning_is_no_help_it_says_so(app):
    ws = lanes(40)
    quick(ws, "|".join(f"Sample {i}" for i in range(1, 41)))
    ws.edit("Gel Width", lambda p: setattr(p.style, "gel_width_in", 1))   # 40 lanes in an inch: too tight at any angle
    for angle in (0, 45, 90):
        ws.set_label_angle(angle)
        assert ws.lane_label_overlap == "shorten", angle


def test_group_labels_of_one_row_count_and_rows_are_not_mixed(app):
    ws = lanes(10)
    quick(ws, "WT{A|B}|KO{C|D}|x{E|F}|y{G|H}|z{I|J}")
    assert len(ws.project.rows) == 2 and ws.lane_label_overlap is None
    quick(ws, "untreated control cells{A|B}|treated with inhibitor{C|D}|x{E|F}|y{G|H}|z{I|J}")
    assert ws.lane_label_overlap == "shorten"   # Set 45° turns lane labels, not these
    quick(ws, "a long label over all of them{A|B|C|D|E|F|G|H|I|J}")
    assert ws.lane_label_overlap is None   # the rows are apart


def test_overlap_side_by_side_and_for_one_gel_on_its_own(app):
    ws = lanes(5, gels=2, side=True)
    quick(ws, LONG)
    assert ws.project.lane_count == 10 and ws.lane_label_overlap == "turn"   # ten lanes across the figure
    ws.show_gel(None)   # five across the same width
    assert ws.shows_gel and ws.lane_label_overlap is None
    ws.show_figure()
    assert ws.lane_label_overlap == "turn"


def test_the_labels_tab_warns_and_sets_45(bench):
    pkg = figure(1)
    ops.set_dividers(pkg.project, [24 * i for i in range(1, 10)], 240, 160)
    ops.apply_quick_labels(pkg.project, LONG)
    b = bench(pkg)
    panel = b.w.inspector.panels["labels"]
    b.ws.set_tab("labels")
    settle()
    assert panel.overlap_row.isVisible() and panel.set_45.isVisible()
    panel.set_45.click()
    settle()
    assert b.ws.project.label_angle == 45 and not panel.overlap_row.isVisible()


# ---------------------------------------------------------------------------------------------------- guessed sizes


def with_guesses(ws, rows):
    ws.edit("no ladder", lambda p: setattr(p, "ladder", None))
    ws.choose_preset(PLUS.id)
    ws.edit("ticks", lambda p: [p.ladder.bands.append(LadderBand(y=y, strip=k)) for y, k in rows])
    ws.assign_top_down()


def test_the_line_counts_what_is_exported(app):
    ws = workspace(figure(1, 2))
    assert ws.guessed_export_sizes == 0
    with_guesses(ws, [(60, None), (130, None), (60, 1)])
    assert ws.guessed_export_sizes == 3
    svg = ws.export_bytes("svg").decode()   # an export prints the size without a question mark, as the line says
    assert ">250<" in svg and "250?" not in svg
    ws.show_gel(1)
    assert ws.guessed_export_sizes == 1
    ws.show_figure()
    ws.set_tick(0, 250)
    assert ws.guessed_export_sizes == 2
    ws.set_tick(1, None, ignore=True)
    assert ws.guessed_export_sizes == 1
    ws.confirm_ticks()
    assert ws.guessed_export_sizes == 0


def test_side_by_side_only_the_gel_whose_sizes_print_counts(app):
    ws = workspace(figure(1, 2, side_by_side=True))
    with_guesses(ws, [(60, None), (130, None), (60, 1)])
    assert ws.guessed_export_sizes == 2


def test_the_words_for_guesses(app, bench):
    ws = workspace(figure(1, 2))
    assert ws.guessed_sizes_note(0) is None
    assert ws.guessed_sizes_note(1) == "1 ladder size is still a guess. Exports don't mark it."
    assert ws.guessed_sizes_note(3) == "3 ladder sizes are still guesses. Exports don't mark them."
    assert ws.guessed_figures_note is None
    with_guesses(ws, [(60, None), (60, 1)])
    assert ws.guessed_figures_note == "Ladder sizes are still guesses in figure 1."
    ws.duplicate_figure()
    ws.confirm_ticks()
    ws.duplicate_figure(1)
    assert ws.guessed_figures_note == "Ladder sizes are still guesses in figures 1 and 2."
    b = bench(figure(1))
    with_guesses(b.ws, [(60, None)])
    b.ws.set_tab("export")
    settle()
    panel = b.w.inspector.panels["export"]
    assert panel.guess_row.isVisible()
    panel.check.click()
    settle()
    assert b.ws.inspector_tab == "ladder"
    b.w.inspector.panels["ladder"].confirm.click()
    b.ws.set_tab("export")
    settle()
    assert not panel.guess_row.isVisible()


# ---------------------------------------------------------------------------------------------------- the figure's width


def page(ws, tmp_path):
    """The figure's page as a PDF, in mm."""
    f = tmp_path / "page.pdf"
    f.write_bytes(ws.export_bytes("pdf"))
    with pikepdf.open(f) as pdf:
        x0, y0, x1, y1 = (float(v) for v in pdf.pages[0].mediabox)
    return (x1 - x0) / 72 * 25.4, (y1 - y0) / 72 * 25.4


@pytest.mark.parametrize("gels,side", [(1, False), (3, False), (2, True)])
def test_the_figure_is_made_as_wide_as_asked(app, tmp_path, gels, side):
    ws = lanes(5 if side else 10, gels, side)
    with_guesses(ws, [(60, None), (66, None), (72, None)])
    ws.add_name(60, "a band with a long name"), ws.add_name(130, "Band B")
    quick(ws, "strain: " + LONG)

    def check(mm):
        size, n = (dict(ws.project.style.text_sizes), ws.project.style.size), ws.undo.index()
        ws.set_figure_width(mm)
        assert ws.undo.index() == n + 1
        w, h = page(ws, tmp_path)
        assert abs(w - mm) < 0.2 and (dict(ws.project.style.text_sizes), ws.project.style.size) == size
        assert ws.figure_size_text == f"{ws.export_subject or 'Figure'}: {mm} × {h:.0f} mm"
        ws.set_figure_width(mm)
        assert ws.undo.index() == n + 1   # it is that wide already
    check(85), check(180)
    if gels > 1:   # one gel on view: its own page
        ws.show_gel(1)
        check(85)
        assert ws.figure_size_text.startswith("Gel 2: 85 × ")


def test_labels_too_wide_for_it_are_said(app, tmp_path):
    ws = lanes(10)
    ws.add_name(60, "a very long band name " * 4)
    ws.set_figure_width(85)
    w, h = page(ws, tmp_path)
    assert w > 90 and ws.figure_size_text == f"Figure: {w:.0f} × {h:.0f} mm"
    assert ws.figure_width_note == f"{w:.1f} mm wide is the closest to 85 mm with these labels."
    ws.edit("Name", lambda p: setattr(p, "annotations", []))   # another page: it is only a size again
    assert ws.figure_width_note is None
    ws.set_figure_width(85)
    assert ws.figure_size_text.startswith("Figure: 85 × ") and ws.figure_width_note is None


def test_the_search_takes_the_best_of_what_there_is():
    f = lambda w: w * 72 + 28   # noqa: E731
    assert [layouts.gel_width_for_page(t, 1, 8, f) for t in (100, 90, 900)] == [1, 1, 8]
    w = layouts.gel_width_for_page(120, 1, 8, lambda w: w * 72 + (60 if w < 1.2 else 20))
    assert abs(w * 72 + 20 - 120) < 0.05


# ---------------------------------------------------------------------------------------------------- notes


def test_what_was_copied_or_pasted_is_said(app):
    ws = workspace(figure(1, 2))
    said = heard(ws)
    text = ws.scheme_text(False)
    assert ws.paste_scheme(text, False) and said[-1] == "Pasted labels"
    assert ws.copy_figure() and said[-1] == "Copied figure"
    ws.show_gel(1)
    assert ws.copy_figure() and said[-1] == "Copied Gel 2"
    assert ws.copy_figure(whole=True) and said[-1] == "Copied figure"


def test_saved_files_can_be_shown(bench, tmp_path, monkeypatch):
    b = bench(figure(1))
    w = b.w
    from PySide6.QtWidgets import QFileDialog
    monkeypatch.setattr(QFileDialog, "getSaveFileName", staticmethod(lambda *a, **k: (str(tmp_path / "Blot 1.pdf"), "")))
    w.export("pdf")
    settle()
    assert (tmp_path / "Blot 1.pdf").exists() and "Saved Blot 1.pdf" in w.hint_label.text() and w.show_files_button.isVisible()
    shown = []
    monkeypatch.setattr("gelscribe.app.window.show_in_folder", lambda files: shown.append([str(f) for f in files]))
    w.show_files_button.click()
    assert shown == [[str(tmp_path / "Blot 1.pdf")]]
    b.ws.say_done("Copied figure")
    settle()
    assert w.hint_label.text() == "Copied figure" and not w.show_files_button.isVisible()
    w._note_timer.timeout.emit()   # its seconds are over
    settle()
    assert w.hint_label.text() != "Copied figure"


# ---------------------------------------------------------------------------------------------------- nothing is cut off


def test_every_tab_fits_the_inspector(bench):
    pkg = figure(1, 2)
    p = pkg.project
    ops.set_dividers(p, [24 * i for i in range(1, 10)], 240, 160)
    ops.apply_quick_labels(p, "Strain, µM: " + LONG)
    p.ladder.bands = [LadderBand(y=y, size=70, auto=True) for y in (20, 60, 90)]
    p.annotations = [BandAnnotation(y=80, text="a long band name here, very long")]
    p.measure.boxes = [BandBox(rect=PixelRect(40, 95, 60, 117), name="a long name of a box that goes on", source="found")]
    b = bench(pkg)
    ins = b.w.inspector
    for c in ins.panels["figure"].cards.values():
        c.set_open(True)
    for gel in (None, 1):
        b.ws.choose_gel(gel)
        for tab in ("labels", "ladder", "names", "measure", "figure", "export"):
            b.ws.set_tab(tab)
            settle()
            panel = ins.panels[tab]
            assert ins.width() == ins.BASE_WIDTH, (tab, gel, ins.needed_width())   # no tab is wider than the others
            assert panel.minimumSizeHint().width() <= ins.scroll.viewport().width(), (tab, gel)
