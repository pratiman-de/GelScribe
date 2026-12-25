"""The Figure tab's cards (what is in them, what is remembered, what the closed ones say), and the two channels of a scan in the window:
linked however they came in, with the settings for new scans."""
import numpy as np
import pytest

from PySide6.QtCore import Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QAbstractButton, QCheckBox

from bench import figure, scan, settle
from kit import make_zip, tiff
from test_app import app   # noqa: F401 (fixture)
from test_figure_column import until
from test_overlay_app import scan700, scan800
from test_workspace_audit import bench, fresh_settings, workspace   # noqa: F401 (fixtures)

from gelscribe.app import new_scans, settings
from gelscribe.app.figure_panel import CARDS_KEY, align_summary, contrast_summary, line_summary, pixels_summary, rotation_summary, size_summary
from gelscribe.app.workspace import Workspace
from gelscribe.core import links, ops
from gelscribe.core.model import PixelRect
from gelscribe.core.package import GelPackage

K = Qt.Key


def tab(b):
    b.ws.set_tab("figure")
    settle()
    return b.w.inspector.panels["figure"]


# ---------------------------------------------------------------------------------------------------- the cards


def test_the_controls_work_in_their_cards_each_as_one_step(bench):
    b = bench(figure(1, 2))
    ws, panel = b.ws, tab(b)
    for c in panel.cards.values():
        c.set_open(True)
    settle()

    def press(name, changed):
        w = next(w for w in panel.findChildren(QAbstractButton) if w.isVisible() and name in (w.text(), w.accessibleName(), w.toolTip()))
        before, n = ws.project.to_json(), ws.undo.index()
        w.click()
        settle()
        assert changed(ws.project), name
        assert ws.undo.index() == n + 1, name
        ws.undo.undo()
        settle()
        assert ws.project.to_json() == before, name
    press("Invert", lambda p: p.display.invert)
    press("Auto", lambda p: (p.display.black, p.display.white) != (0, 1))
    press("Bands are dark on light", lambda p: not p.display.bands_dark)
    press("Flip Horizontally", lambda p: ws.is_flipped(True))
    press("Flip Vertically", lambda p: ws.is_flipped(False))
    press("180°", lambda p: p.turn == 2)
    press("⟳ 90°", lambda p: p.turn == 1)
    press("⟲ 90°", lambda p: p.turn == 3)
    press("Also paint the old gray wedges", lambda p: not p.fill_padding)
    press("Border around the gel", lambda p: not p.style.border)
    width = ws.project.style.gel_width_in
    press("180 mm", lambda p: p.style.gel_width_in > width)
    press("↓", lambda p: p.stack_order == [1, None])
    shift = ws.project.main_shift
    press("→", lambda p: p.main_shift != shift)
    rows = panel.keep_rows.findChildren(QCheckBox)
    assert len(rows) == 2   # every gel's own switch
    for g, r in zip((None, 1), rows):
        was = ws.project.is_strict(g)
        r.click()
        settle()
        assert ws.project.is_strict(g) != was
        ws.undo.undo()
        settle()


def test_a_header_opens_and_closes_its_card_and_that_is_remembered(bench):
    b = bench(figure(1))
    panel = tab(b)
    crop, contrast = panel.cards["crop"], panel.cards["contrast"]
    assert contrast.is_open and not crop.is_open and crop.summary.text() == "240 × 160 px" and crop.summary.isVisible()
    assert not panel.edit_crop.isVisible()
    QTest.mouseClick(crop.head, Qt.MouseButton.LeftButton)
    settle()
    assert crop.is_open and panel.edit_crop.isVisible() and not crop.summary.isVisible()   # open, the card itself says it
    QTest.mouseClick(contrast.head, Qt.MouseButton.LeftButton)
    settle()
    assert not contrast.is_open and not panel.invert.isVisible()
    assert settings().value(CARDS_KEY) == "crop"
    QTest.mouseClick(crop.head, Qt.MouseButton.LeftButton)
    assert settings().value(CARDS_KEY) == ""   # all closed is remembered too


def test_a_tool_opens_its_card_in_this_window_only(bench):
    b = bench(figure(1, 2, 3))
    panel, ws = tab(b), b.ws
    for c in panel.cards.values():
        c.set_open(False)
    ways = {"crop": lambda: ws.set_tool("crop"), "rotate": lambda: ws.set_tool("straighten"), "contrast": ws.show_brightness_contrast,
            "pixels": ws.show_original_pixels}
    b.w.resize(1200, 520)
    settle()
    for name, ask in ways.items():
        ws.set_tool("select")
        ws.set_tab("export")
        settle()
        ask()
        QTest.qWait(120)
        card = panel.cards[name]
        assert ws.inspector_tab == "figure" and card.is_open, name
        y = card.head.mapTo(b.w.inspector.scroll.viewport(), card.head.rect().topLeft()).y()
        assert 0 <= y < b.w.inspector.scroll.viewport().height() - 20, (name, y)
    assert settings().value(CARDS_KEY) == ""   # which cards start open is the user's


def test_the_gels_lead_only_when_there_is_one_to_choose(bench):
    b = bench(figure(1))
    panel = tab(b)

    def order():
        return sorted((panel.gels, panel.image, panel.whole), key=lambda w: w.y())
    assert order() == [panel.image, panel.gels, panel.whole] and not panel.cards["align"].isVisible() and not panel.cards["line"].isVisible()
    b.ws.add_gel(scan(2), "g2.png")
    settle()
    assert order() == [panel.gels, panel.image, panel.whole] and panel.cards["line"].isVisible()


def test_the_summaries_say_how_things_stand(app):
    ws = workspace(figure(1))
    assert contrast_summary(ws) == "Full range"
    ws.auto_contrast()
    assert contrast_summary(ws) == "Auto range"
    ws.change_contrast(lambda d: (setattr(d, "invert", True), setattr(d, "gamma", 1.2)), levels=False)
    assert contrast_summary(ws) == "Auto range, gamma 1.20, inverted"
    ws.change_contrast(lambda d: (setattr(d, "black", 13 / 255), setattr(d, "white", 174 / 255)))
    assert contrast_summary(ws) == "Range 13–174, gamma 1.20, inverted"
    assert (rotation_summary(ws), pixels_summary(ws)) == ("Not rotated", "Kept")
    ws.turn_active(2)
    assert rotation_summary(ws) == "Half turn"
    ws.turn_active(2)
    ws.set_strict(False)
    ws.set_rotation(4.9)
    ws.flip_active(True)
    assert rotation_summary(ws).endswith("4.9°, flipped") and pixels_summary(ws) == "Not kept: exports carry the adjustments"
    ws.edit("Gel Width", lambda p: setattr(p.style, "gel_width_in", 3.2))
    assert size_summary(ws).startswith("3.2 in, ") and ws.figure_size_text == "Figure: " + size_summary(ws)[len("3.2 in, "):]

    ws = workspace(figure(1, 2))
    assert line_summary(ws.project).startswith("Black, ")
    ws.set_strict(True, None), ws.set_strict(False, 1)
    assert pixels_summary(ws) == "Kept for 1 of 2 gels"
    ws.set_strict(False, None)
    assert pixels_summary(ws) == "Not kept: every gel is adjusted"
    ws.set_strict(True, None), ws.set_strict(True, 1)
    assert pixels_summary(ws) == "Kept for every gel"
    ws.set_separator("#cc0000"), ws.set_separator_width(3)
    assert line_summary(ws.project) == "#cc0000, 3 pt"
    ws.set_strict(False, 1)
    ws.choose_gel(1)
    ws.set_shift(12.5), ws.set_scale(1.025)
    assert align_summary(ws) == "Shift 12.5 px, stretch 2.5%"
    ws.set_same_scan(1, (None,))
    assert align_summary(ws).endswith(", linked")


def test_a_closed_card_still_shows_a_problem_or_a_note(bench):
    b = bench(figure(1))
    panel = tab(b)
    size = panel.cards["size"]
    b.ws.set_figure_width(5)   # can't be had
    settle()
    note = b.ws.figure_width_note
    assert note and size.problem.isVisible() and size.problem.text() == note
    size.set_open(True)
    settle()
    assert not size.problem.isVisible() and panel.width_note.isVisible() and panel.width_note.text() == note
    b = bench(figure(1, 2))
    panel = tab(b)
    b.ws.choose_gel(1)
    b.ws.auto_align()
    settle()
    align = panel.cards["align"]
    assert b.ws.align_note and not align.is_open and b.ws.align_note in (align.summary.text(), align.problem.text())


def test_the_pixels_line_says_why_things_are_gray(bench):
    b = bench(figure(1))
    panel = tab(b)
    assert panel.kept_line.isVisible() and panel.kept_line.text().endswith("Pixels kept: brightness on screen only, rotation off")
    b.ws.set_strict(False)
    settle()
    assert not panel.kept_line.isVisible()


def test_a_number_typed_in_a_card_is_kept_when_it_closes(bench):
    b = bench(figure(1))
    panel, ws = tab(b), b.ws
    ws.set_strict(False)
    panel.cards["rotate"].set_open(True)
    settle()
    n = ws.undo.index()
    panel.angle.setFocus()
    panel.angle.selectAll()
    QTest.keyClicks(panel.angle, "2.5")
    QTest.mouseClick(panel.cards["rotate"].head, Qt.MouseButton.LeftButton)
    settle()
    assert ws.project.rotate_deg == 2.5 and ws.undo.index() == n + 1


def test_it_fits_whatever_the_gels_are_called(bench):
    pkg = figure(1)
    for k in range(2, 6):
        pkg.add_strip(scan(k), f"2026-12-23 membrane {k} long exposure second replicate with the loading control.png")
    b = bench(pkg)
    panel, ins = tab(b), b.w.inspector
    for c in panel.cards.values():
        c.set_open(True)
    for side in ("top_to_bottom", "side_by_side"):
        b.ws.set_arrangement(side)
        for g in (None, 4):
            b.ws.choose_gel(g)
            settle()
            assert panel.minimumSizeHint().width() <= ins.scroll.viewport().width() and ins.width() == ins.BASE_WIDTH, (side, g)


# ---------------------------------------------------------------------------------------------------- linked gels


def linked(adjust=True):
    """S_700 (gel 1), S_800 (gel 2), another scan (gel 3) and the overlay of the first two (gel 4, chosen)."""
    pkg = GelPackage.create(scan700(), "S_700.png")
    pkg.add_strip(scan800(), "S_800.png")
    pkg.add_strip(scan700(), "U.png")
    pkg.project.strict = not adjust
    if adjust:
        for s in pkg.project.strips:
            s.strict = False
    ws = workspace(pkg)
    k = ws.add_overlay(None, 1)
    ws.settle()
    return ws, k


def shape(ws, g):
    """A gel's shared geometry, its crop as its own pixels show it."""
    p = ws.project
    w, h = ws.gel_size(g)
    if g is None:
        c = p.effective_crop(w, h)
        return p.turn, p.flip, p.rotate_deg, (c.x0, c.y0, c.x1, c.y1)
    s = p.strips[g - 1]
    x0, x1 = p.kept_columns(g, w, *ws.gel_size(None))
    y0, y1 = s.used_rows(h)
    return s.turn, s.flip, s.rotate_deg, (x0, y0, x1, y1)


def test_a_live_crop_on_one_moves_all_three_in_one_step(app):
    ws, k = linked()
    before = ws.project.to_json()
    ws.active_strip = k
    ws.set_tool("crop")
    w, h = ws.gel_size(k)
    n = ws.undo.index()
    for d in (3, 5, 8):
        ws.live_strip_crop(PixelRect(d, d + 1, w - d, h - d))
        assert shape(ws, None) == shape(ws, 1) == shape(ws, k)   # as it goes
    ws.end_gesture("Gel Crop")
    assert ws.undo.index() == n + 1 and shape(ws, None)[3] == (8, 9, w - 8, h - 8) and shape(ws, 1) == shape(ws, k) == shape(ws, None)
    assert shape(ws, 2)[3] == (0, 0, *ws.gel_size(2)) or ws.project.strips[1].top is None   # U.png stays as it is
    ws.undo.undo()
    assert ws.project.to_json() == before
    ws.active_strip = None
    ws.live_crop(PixelRect(20, 10, w - 20, h - 10))
    ws.end_gesture("Crop")
    assert shape(ws, 1)[3] == shape(ws, k)[3] == (20, 10, w - 20, h - 10)


def test_turn_and_flip_on_the_overlay_go_to_all_three(app):
    ws, k = linked()
    ws.active_strip = k
    ws.turn_active(1)
    ws.flip_active(True)
    ws.settle()
    assert shape(ws, None) == shape(ws, 1) == shape(ws, k) and ws.project.turn == 1 and ws.project.strips[1].turn == 0
    ws.undo.undo(), ws.undo.undo()
    assert [ws.project.turn, ws.project.strips[0].turn, ws.project.strips[k - 1].turn] == [0, 0, 0]


def test_the_link_switch_is_a_step_each_way(app):
    ws, k = linked()
    ws.set_linked(False, k)
    assert ws.undo.undoText() == "Unlink Gels" and not ws.project.strips[k - 1].overlay.linked
    ws.active_strip = None
    ws.set_rotation(2)   # green, still linked as the other channel of the scan, goes along; the overlay doesn't
    assert (ws.project.strips[0].rotate_deg, ws.project.strips[k - 1].rotate_deg) == (2, 0)
    ws.set_linked(True, k)
    ws.settle()
    assert ws.undo.undoText() == "Link Gels" and shape(ws, k) == shape(ws, None) == shape(ws, 1)


def test_a_rotation_is_refused_while_one_keeps_its_pixels(app):
    ws, k = linked(adjust=False)
    before = ws.project.to_json()
    ws.active_strip = k
    why = "Gel 1 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 1 first."
    ws.set_rotation(1.5)
    assert ws.project.to_json() == before and ws.link_note == why
    asked = []
    ws.ask_straighten.connect(asked.append)
    ws.straighten((10, 10), (100, 14))
    assert ws.project.to_json() == before and asked == []
    ws.choose_gel(1)
    assert ws.link_note is None   # the note goes with another gel chosen
    ws.flip_active(False)
    assert shape(ws, None) == shape(ws, 1) == shape(ws, k)


def test_same_scan_is_a_switch_and_ticks_go_both_ways(app):
    pkg = figure(1, 2)
    pkg.project.ladder.bands = []
    ws = workspace(pkg)
    assert ws.same_scan_candidates(1) == [None] and ws.same_scan_candidates(None) == [1]
    ws.choose_gel(1)
    ws.set_same_scan(1, (None,))
    assert ws.undo.undoText() == "Link Scans" and ws.project.strips[0].same_scan_as == "g1.png"
    ws.add_tick(50, 70, 1)

    def ys(g):
        return [b.y for b in ws.project.ladder.bands if b.strip == g]
    assert ys(1) == ys(None) and len(ys(1)) == 1
    ws.set_same_scan(1, None)
    assert ws.undo.undoText() == "Unlink Scans" and ws.project.strips[0].same_scan_as is None
    ws.undo.undo()
    assert ws.project.strips[0].same_scan_as == "g1.png"


# ---------------------------------------------------------------------------------------------------- new scans


def channel(top):
    """A raw channel whose picture is mostly dark, as a scanner's is."""
    y, x = np.mgrid[0:32, 0:48]
    return tiff((3 + ((x * 7 + y * 5) % top) ** 2 // top).astype(np.float16), tile=(16, 16))


C700, C800 = channel(900), channel(300)


@pytest.fixture
def folder(tmp_path):
    (tmp_path / "X_700.TIF").write_bytes(C700)
    (tmp_path / "X_800.TIF").write_bytes(C800)
    (tmp_path / "X.zip").write_bytes(make_zip([("X/X_700.TIF", C700), ("X/X_800.TIF", C800)]))
    return tmp_path


def opened(path, **on):
    """A window's workspace on a new project from path, the other channel offered."""
    for key, v in on.items():
        settings().setValue({"overlay": new_scans.OVERLAY_KEY, "invert": new_scans.INVERT_KEY, "adjust": new_scans.ADJUST_KEY}[key], v)
    ws = Workspace(new_scans.new_package(path))
    ws.look_for_second_channel(path)
    until(lambda: ws.second_channel_offer is not None)
    return ws


@pytest.mark.parametrize("overlay", [True, False])
@pytest.mark.parametrize("path", ["file", "add gel", "zip", "new figure"])
def test_gel_2_follows_gel_1_however_the_channels_came_in(app, folder, path, overlay):
    if path == "new figure":
        settings().setValue(new_scans.OVERLAY_KEY, overlay)
        ws = workspace(figure(1))
        assert ws.add_figure_from(folder / "X.zip") == 2
        until(lambda: ws.second_channel_offer is not None)
    else:
        ws = opened(folder / ("X.zip" if path == "zip" else "X_700.TIF"), overlay=overlay)
    if path == "add gel":
        ws.second_channel_offer = None
        ws.add_gel(C800, "X_800.TIF")
    else:
        ws.add_second_channel()
    p = ws.project
    made = next((i + 1 for i, s in enumerate(p.strips) if s.overlay is not None), None)
    assert (made is not None) == (overlay and path != "add gel")
    if made:
        ws.active_strip = made
        ws.remove_active_gel()
    assert len(ws.project.strips) == 1 and links.group_of(ws.project, 1) is not None
    ws.settle()
    ws.active_strip = None
    ws.set_tool("crop")
    ws.live_crop(PixelRect(4, 3, 44, 29))
    ws.end_gesture("Crop")
    s = ws.project.strips[0]
    assert (s.left, s.top, s.right, s.bottom) == (4, 3, 44, 29)
    ws.set_strict(False, None), ws.set_strict(False, 1)
    ws.active_strip = None
    ws.set_rotation(1.5)
    assert ws.project.rotate_deg == ws.project.strips[0].rotate_deg == 1.5 and ws.link_note is None
    ws.add_tick(10, 15, None)
    assert [b.y for b in ws.project.ladder.bands if b.strip is None] == [b.y for b in ws.project.ladder.bands if b.strip == 1] != []


def test_new_scans_start_inverted_when_set(app, folder):
    ws = opened(folder / "X.zip", invert=True)
    assert ws.project.display.invert and not ws.project.display.bands_dark   # inverted on screen; bright bands in the values
    ws.add_second_channel()
    a, o = ws.project.strips
    assert a.display.invert and not a.display.bands_dark and not o.display.invert   # the overlay is GelScribe's own
    ws.add_gel(channel(500), "Other_700.TIF")
    assert ws.project.strips[-1].display.invert
    ws.add_gel(scan(1), "Plain.png")
    assert not ws.project.strips[-1].display.invert
    assert ws.add_figure_from(folder / "X.zip") == 2 and ws.project.display.invert


def test_adjusted_pixels_for_every_gel_when_set(app):
    settings().setValue(new_scans.ADJUST_KEY, True)
    ws = workspace(figure(1))
    assert ws.project.strict
    ws.add_gel(scan(2), "b.png")
    assert not ws.project.strict and ws.project.strips[0].strict is False
    ws.set_strict(True, None)
    ws.add_gel(scan(3), "c.png")
    assert ws.project.strict   # as the user set it
    ws.undo.undo(), ws.undo.undo(), ws.undo.undo()
    assert not ws.project.strips and ws.project.strict   # undone with the gel
    ws.add_figure(figure(4, 5))
    assert not ws.project.strict and ws.project.strips[0].strict is False
    settings().setValue(new_scans.ADJUST_KEY, False)
    ws = workspace(figure(1))
    ws.add_gel(scan(2), "b.png")
    assert ws.project.strict


def test_the_words_of_the_settings_and_the_question():
    assert (new_scans.add_button_title(True), new_scans.add_button_title(False)) == ("Add Both", "Add It")
    assert new_scans.offer_message("X_800.TIF", True) == "This scan has a second channel, X_800.TIF. Add it and a color overlay?"
    assert new_scans.offer_message("X_800.TIF", False) == "This scan has a second channel, X_800.TIF. Add it?"
