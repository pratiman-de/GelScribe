"""Add Overlay, Brightness & Contrast for one channel of a colour gel, and the offer of a LI-COR scan's other channel, in the app.
The same cases as the Mac tests (OverlayAppTests.swift), on a Workspace and a window that is never shown (offscreen). Every image
here is made in code."""
from pathlib import Path

import copy

import numpy as np
import pytest
from PySide6.QtCore import QThreadPool
from PySide6.QtWidgets import QApplication

QApplication.instance() or QApplication([])   # before anything draws

from test_app import app, close, settle, show   # noqa: F401 (fixtures)
from test_float_counts import float_tiff
from test_overlay import scan700, scan800

from gelscribe.app.dialogs import MessageDialog
from gelscribe.app.main import Controller
from gelscribe.app.overlay_dialog import AddOverlayDialog
from gelscribe.app.workspace import (OverlayCandidate, OverlayChoice, SecondChannelOffer, Workspace, display_key,
                                     second_channel)
from gelscribe.core import overlay, render
from gelscribe.core.image import SourceImage
from gelscribe.core.model import ChannelLevels, DisplayChannels, DisplaySettings
from gelscribe.core.package import GelPackage


def workspace(gels) -> Workspace:
    """A workspace around gels (file name and bytes; the first is the gel with the lanes)."""
    pkg = GelPackage.create(gels[0][1], gels[0][0])
    for name, data in gels[1:]:
        pkg.add_strip(data, name)
    return Workspace(pkg)


def with_overlay():
    """A workspace with S_700.png (lanes), S_800.png and their overlay (gel 3, chosen)."""
    ws = workspace([("S_700.png", scan700()), ("S_800.png", scan800())])
    k = ws.add_overlay(None, 1)
    assert k is not None
    return ws, k


def counts() -> int:
    return 65535


# ---------------------------------------------------------------------------------------------------- Add Overlay


def test_only_gray_gels_with_a_partner_of_their_size_are_offered(app):
    one = workspace([("S_700.png", scan700())])
    assert not one.can_add_overlay and one.overlay_candidates == []
    odd = workspace([("S_700.png", scan700()), ("S_800.png", scan800(100, 80))])
    assert not odd.can_add_overlay   # two gray gels, two sizes
    ws = workspace([("S_800.png", scan800()), ("other.png", scan800(100, 80)), ("S_700.png", scan700())])
    assert ws.can_add_overlay
    assert [c.place for c in ws.overlay_candidates] == [0, 2]
    assert [c.title for c in ws.overlay_candidates] == ["Gel 1 · S_800.png", "Gel 3 · S_700.png"]
    choice = ws.default_overlay_choice()
    assert choice == OverlayChoice(2, 0)   # 700 red, 800 green, whatever their order
    ws.add_overlay_choice(choice)
    assert len(ws.project.strips) == 3
    assert [c.place for c in ws.overlay_candidates] == [0, 2]   # an overlay is colour: it is no candidate itself


def test_a_gel_is_listed_at_the_size_its_file_has_whatever_its_turn(app):
    wide, tall = scan700(120, 80), scan800(80, 120)
    ws = workspace([("a.png", wide), ("b.png", tall)])
    assert not ws.can_add_overlay
    ws.project.strips[0].turn = 1   # turned a quarter: it is shown 120 x 80 now, but its file is 80 x 120
    ws.refresh_caches()
    assert not ws.can_add_overlay
    ws = workspace([("a.png", wide), ("c.png", scan800(120, 80))])
    ws.project.strips[0].turn = 1   # shown 80 x 120, stored 120 x 80 like the other: still a pair
    ws.refresh_caches()
    assert ws.can_add_overlay
    assert [(c.width, c.height) for c in ws.overlay_candidates] == [(120, 80), (120, 80)]
    assert ws.overlay_problem(ws.default_overlay_choice()) is None


def test_the_defaults_follow_the_names_else_the_order():
    def c(place, name, w=10):
        return OverlayCandidate(place, None if place == 0 else place, name, w, 10)
    assert Workspace.overlay_defaults([c(0, "a.png"), c(1, "b.png")]) == (0, 1)
    assert Workspace.overlay_defaults([c(0, "M_800.tif"), c(1, "M_680.tif")]) == (1, 0)
    assert Workspace.overlay_defaults([c(0, "a.png"), c(1, "b.png", 20), c(2, "c.png"), c(3, "d.png", 20)]) == (0, 2)
    assert Workspace.overlay_defaults([c(0, "a.png", 20), c(1, "x_700.png"), c(2, "b.png", 20), c(3, "y.png")]) == (1, 3)
    assert Workspace.overlay_defaults([c(0, "a.png")]) is None
    # green: the next of its size after red, from the top again after the last
    assert Workspace.overlay_defaults([c(0, "a.png"), c(1, "x_700.png")]) == (1, 0)


def test_an_invalid_choice_says_why_in_one_line(app):
    ws = workspace([("a.png", scan700()), ("b.png", scan800()), ("c.png", scan700(100, 80)), ("d.png", scan800(100, 80))])
    assert ws.overlay_problem(OverlayChoice(0, 1)) is None
    assert ws.overlay_problem(OverlayChoice(1, 1)) == "Red and green are the same gel."
    assert ws.overlay_problem(OverlayChoice(0, 2)) == "Gel 1 is 120 × 80 px and Gel 3 is 100 × 80 px. They must be the same size."
    assert ws.overlay_problem(OverlayChoice(0, 7)) == "Choose two gray gels."
    assert ws.overlay_problem(OverlayChoice(-1, -1)) == "Choose two gray gels."


def test_adding_is_one_undo_step_and_chooses_the_new_gel(app):
    ws = workspace([("S_700.png", scan700()), ("S_800.png", scan800())])
    ws.active_strip = None
    ws.inspector_tab = "labels"
    ws.add_overlay_choice(ws.default_overlay_choice())
    assert len(ws.project.strips) == 2 and ws.active_strip == 2 and ws.inspector_tab == "figure"
    o = ws.project.strips[1].overlay
    assert o.red == "S_700.png" and o.green == "S_800.png"
    assert ws.undo.count() == 1 and ws.undo.undoText() == "Add Overlay"
    ws.undo.undo()
    assert len(ws.project.strips) == 1 and ws.active_strip is None
    ws.undo.redo()
    assert len(ws.project.strips) == 2 and ws.strip_working(2) is not None


def test_an_error_is_told_as_add_gel_tells_it(app):
    ws = workspace([("S_700.png", scan700()), ("S_800.png", scan800(100, 80))])
    told = []
    ws.problem_raised.connect(lambda title, message: told.append((title, message)))
    assert ws.add_overlay(None, 1) is None
    why = "Gel 1 is 120×80 pixels and gel 2 100×80. An overlay needs two scans of the same size."
    assert ws.problem == ("Can't add the overlay", why) and told == [ws.problem]
    assert len(ws.project.strips) == 1 and ws.undo.count() == 0


def test_the_dialog_starts_at_the_defaults_and_adds_only_a_valid_choice(app):
    ws = workspace([("S_800.png", scan800()), ("other.png", scan800(100, 80)), ("S_700.png", scan700())])
    d = AddOverlayDialog(None, ws)
    assert d.windowTitle() == "Add Overlay"
    assert d.pickers["red"].currentText() == "Gel 3 · S_700.png" and d.pickers["green"].currentText() == "Gel 1 · S_800.png"
    assert d.choice() == OverlayChoice(2, 0) and d.add.isEnabled() and d.why.isHidden() and d.add.text() == "Add"
    assert d.cancel.text() == "Cancel"
    d.pickers["green"].setCurrentIndex(d.pickers["red"].currentIndex())
    assert not d.add.isEnabled() and d.why.text() == "Red and green are the same gel."
    d.pickers["green"].setCurrentIndex(0)
    assert d.add.isEnabled() and d.why.text() == ""


def test_the_window_offers_add_overlay_only_when_it_is_possible(app):
    pkg = GelPackage.create(scan700(), "S_700.png")
    w = show(Controller(app), pkg)
    try:
        assert not w.a_add_overlay.isEnabled() and w.a_add_overlay.text() == "Add Overlay…"
        w.ws.add_gel(scan800(), "S_800.png")
        settle()
        gels = w.inspector.panels["figure"].gels
        assert w.a_add_overlay.isEnabled() and gels.overlay_button.isEnabled()
        assert gels.overlay_button.toolTip() == "Two gray scans of the same size as one color gel, red and green, on the same lanes"
        w.ws.add_overlay_choice(w.ws.default_overlay_choice())
        settle()
        sentence = w.ws.project.overlay_sentence(2)
        rows = [gels.list.item(i).text() for i in range(gels.list.count())]
        assert "R+G" in rows[2] and "R+G" not in rows[0] + rows[1]
        assert gels.list.item(2).toolTip().split("\n")[0] == sentence
        gels.align_card.set_open(True)
        settle()
        assert gels.made.isVisibleTo(gels) and gels.made.text() == sentence   # the chosen gel's summary
        w.ws.choose_gel(None)
        settle()
        assert not gels.made.isVisibleTo(gels)
    finally:
        close(w)


# ---------------------------------------------------------------------------------------------------- one channel's levels


def test_the_overlay_starts_on_red_and_each_channel_gets_its_own_levels(app):
    ws, k = with_overlay()
    assert ws.active_strip == k and ws.active_is_color and ws.contrast_channel == "red"
    before = ws.project.strips[k - 1].display
    ws.change_contrast(lambda d: setattr(d, "black", 0.2))
    d = ws.project.strips[k - 1].display
    assert d.channels.red.black == 0.2 and d.channels.red.white == before.channels.red.white
    assert d.black == before.black and d.channels.green == before.channels.green and d.channels.blue is None
    # blue had no range of its own: its first change makes one, from the shared range
    ws.contrast_channel = "blue"
    assert ws.contrast_display.black == d.black and ws.contrast_display.white == d.white
    ws.change_contrast(lambda x: x)   # nothing moves: no range is made
    assert ws.project.strips[k - 1].display.channels.blue is None
    ws.change_contrast(lambda x: setattr(x, "white", 0.5))
    d = ws.project.strips[k - 1].display
    assert d.channels.blue == ChannelLevels(before.black, 0.5)
    # gamma and invert are shared, and leave the channels as they are
    ws.change_contrast(lambda x: setattr(x, "gamma", 1.5), levels=False)
    now = ws.project.strips[k - 1].display
    assert now.gamma == 1.5 and now.channels == d.channels
    # All sets the shared range and takes every channel's own away
    ws.contrast_channel = "all"
    ws.change_contrast(lambda x: setattr(x, "black", 0.1))
    d = ws.project.strips[k - 1].display
    assert d.channels.is_empty and d.black == 0.1 and d.gamma == 1.5


def test_a_drag_is_one_undo_step_on_the_channel(app):
    ws, k = with_overlay()
    before = copy.deepcopy(ws.project.strips[k - 1].display)
    count = ws.undo.count()
    ws.contrast_channel = "green"
    for v in (0.001, 0.002, 0.003):
        ws.change_contrast(lambda d, v=v: setattr(d, "black", v), live=True)
    assert ws.undo.count() == count   # nothing recorded while dragging
    ws.end_contrast_change()
    assert ws.project.strips[k - 1].display.channels.green.black == 0.003
    assert ws.undo.count() == count + 1 and ws.undo.undoText() == "Brightness & Contrast"
    ws.undo.undo()
    assert ws.project.strips[k - 1].display == before


def test_gray_gels_have_no_channels_and_work_as_before(app):
    ws, k = with_overlay()
    ws.contrast_channel = "green"
    ws.active_strip = None   # the 700 scan, gray
    assert not ws.active_is_color and ws.contrast_channel == "all"
    ws.contrast_channel = "red"   # nothing to choose on a gray gel
    assert ws.contrast_channel == "all"
    st, gel = ws.contrast_stats, ws.gel_stats
    assert st is gel
    ws.change_contrast(lambda d: (setattr(d, "black", 0.05), setattr(d, "white", 0.3)))
    d = ws.project.display
    assert d.black == 0.05 and d.white == 0.3 and d.channels.is_empty
    assert ws.display_range_text() == ws.export_range_text()
    # back on the overlay, the picker starts again on its first channel range
    ws.active_strip = k
    assert ws.contrast_channel == "red"


def test_the_choice_is_cleared_when_the_active_gel_changes(app):
    ws, k = with_overlay()
    ws.contrast_channel = "blue"
    assert ws.contrast_channel == "blue"
    ws.choose_gel(None)
    ws.choose_gel(k)
    assert ws.channel_choice is None and ws.contrast_channel == "red"


def test_auto_and_the_histogram_use_the_channels_own_values(app):
    ws, k = with_overlay()
    a, b = SourceImage(scan700()), SourceImage(scan800())
    red_v, green_v = (a.pixels.astype(int), b.pixels.astype(int))
    red = ws.contrast_stats
    assert round(red.range[0] * counts()) == red_v.min() and round(red.range[1] * counts()) == red_v.max()
    assert int(red.counts.sum()) == red_v.size
    ws.contrast_channel = "green"
    green = ws.contrast_stats
    assert round(green.range[0] * counts()) == green_v.min() and round(green.range[1] * counts()) == green_v.max()
    assert int(green.counts.sum()) == green_v.size
    assert green is not ws.gel_stats   # not the gray luminance
    ws.auto_contrast()
    assert ws.project.strips[k - 1].display.channels.green == ChannelLevels(*green.auto)
    ws.contrast_channel = "red"
    ws.auto_contrast()
    assert ws.project.strips[k - 1].display.channels.red == ChannelLevels(*red.auto)
    # one channel's Reset: its darkest to brightest, the shared gamma left alone
    ws.change_contrast(lambda d: setattr(d, "gamma", 2), levels=False)
    ws.reset_contrast()
    d = ws.project.strips[k - 1].display
    assert d.channels.red == ChannelLevels(*red.range) and d.gamma == 2
    assert ws.display_range_text() == f"{red_v.min()}–{red_v.max()} of 65535"
    text = ws.export_range_text()
    assert text.startswith(f"red {red_v.min()}–") and ", green " in text and text.endswith(" of 65535")
    # Reset with All still sets gamma to 1
    ws.contrast_channel = "all"
    ws.reset_contrast()
    d = ws.project.strips[k - 1].display
    assert d.gamma == 1 and d.channels.is_empty


def test_the_statistics_leave_padding_out_and_match_the_gray_ones_for_gray_gels(app):
    ws, k = with_overlay()
    w = ws.strip_working(k)
    from gelscribe.core.model import PixelRect
    full = PixelRect(0, 0, w.width, w.height)
    assert ws.strip_working(k).channel_stats(3, full) is None
    gray = ws.working.channel_stats(0, full)
    assert gray is None   # a gray gel has none
    red = w.channel_stats(0, full)
    assert int(red.counts.sum()) == int((~w.padding).sum())
    half = w.channel_stats(0, PixelRect(0, 0, w.width // 2, w.height))
    assert int(half.counts.sum()) < int(red.counts.sum())


def test_a_channel_change_redraws_the_gel(app):
    ws, k = with_overlay()
    before = ws._strip(k, "qview")
    ws.contrast_channel = "green"
    ws.change_contrast(lambda d: setattr(d, "white", 0.001), live=True)
    after = ws._strip(k, "qview")
    assert after is not before
    # the key itself: every channel's range is in it
    d = DisplaySettings()
    plain = display_key(d)
    d.channels.red = ChannelLevels(0, 1)
    red = display_key(d)
    d.channels.red = ChannelLevels(0.1, 1)
    moved = display_key(d)
    d.channels.red = None
    d.channels.blue = ChannelLevels(0.1, 1)
    assert len({plain, red, moved, display_key(d)}) == 4
    assert Workspace.display_key is display_key


def test_a_colour_gel_with_the_lanes_redraws_and_records_every_channel(app):
    r, g = SourceImage(scan700()), SourceImage(scan800())
    data = overlay.tiff_data(overlay.levels(r), overlay.levels(g), r.width, r.height)
    pkg = GelPackage.create(data, "colour.tif")
    ws = Workspace(pkg)
    assert ws.active_is_color and ws.contrast_channel == "all"
    ws.set_strict(False)   # (Strict keeps the original values; the levels then change the screen only)
    before = ws.view_full
    ws.contrast_channel = "green"
    ws.change_contrast(lambda d: setattr(d, "white", 0.01), live=True)
    assert ws.view_full is not before   # the lanes gel's picture too
    ws.end_contrast_change()
    assert ws.project.display.channels.green is not None
    info = ws.export_info().description
    assert "display range red " in info and ", green 4–655" in info and ", blue " in info and info.count(" of 65535") >= 1
    # every channel, as the core words it, not the shared range alone
    assert render.range_text(ws.project.display, ws.value_scale, True) in info


def test_the_picker_shows_only_for_a_colour_gel_and_acts_on_the_channel(app):
    w = show(Controller(app), GelPackage.create(scan700(), "S_700.png"))
    try:
        w.ws.add_gel(scan800(), "S_800.png")
        panel = w.inspector.panels["figure"]
        w.ws.choose_gel(None)
        settle()
        assert panel.channel.isHidden() or not panel.channel.isVisibleTo(panel)
        assert not panel.channel_caption.isVisibleTo(panel)
        w.ws.add_overlay_choice(w.ws.default_overlay_choice())
        settle()
        assert panel.channel.isVisibleTo(panel)
        assert list(panel.channel.buttons) == ["all", "red", "green", "blue"]
        assert [b.text() for b in panel.channel.buttons.values()] == ["All", "Red", "Green", "Blue"]
        assert panel.channel.toolTip() == "Which channel the levels below set. Gamma and Invert are shared by all channels."
        assert panel.channel.buttons["red"].isChecked()
        s = w.ws.value_scale
        assert panel.channel_caption.text() == f"Red only: {w.ws.display_range_text()}"
        panel.channel.buttons["green"].click()
        settle()
        assert w.ws.contrast_channel == "green" and panel.channel.buttons["green"].isChecked()
        assert panel.channel_caption.text().startswith("Green only: ")
        before = w.ws.project.strips[1].display.channels.green
        panel._set_max(s.max_value / 2, False)   # the Maximum field, on the chosen channel
        after = w.ws.project.strips[1].display.channels
        assert after.green != before and after.red == w.ws.project.strips[1].display.channels.red
        panel.channel.buttons["all"].click()
        settle()
        assert panel.channel_caption.text() == "Levels set here replace each channel's own range."
        w.ws.change_contrast(lambda x: setattr(x, "black", 0.01))
        settle()
        assert w.ws.project.strips[1].display.channels.is_empty and panel.channel_caption.text() == ""
    finally:
        close(w)


# ---------------------------------------------------------------------------------------------------- a LI-COR scan's second channel


def test_the_other_channels_name():
    assert second_channel("X_700.TIF") == ("X_800.TIF", True)
    assert second_channel("x_800.tif") == ("x_700.tif", False)
    assert second_channel("Blot 3_800.Tif") == ("Blot 3_700.Tif", False)
    assert second_channel("scan_700") == ("scan_800", True)
    for name in ["X_7000.TIF", "X700.TIF", "_700.tif", "X_680.tif", "X_700_1.tif", "X.tif", "X_700.TIF.png"]:
        assert second_channel(name) is None, name


def raw(top: int, w: int = 48, h: int = 32) -> bytes:
    """A LI-COR-style float TIFF of whole-number counts."""
    yy, xx = np.mgrid[0:h, 0:w]
    return float_tiff(3 + (xx * 7 + yy * 5) % top)


def opened(path: Path) -> Workspace:
    """The workspace of a new project made from path, after the look for the other channel has had time."""
    ws = Workspace(GelPackage.create_from(path))
    ws.look_for_second_channel(path)
    QThreadPool.globalInstance().waitForDone()
    settle()
    return ws


def test_a_raw_scan_with_its_other_channel_next_to_it_offers_both(app, tmp_path):
    (tmp_path / "M_800.TIF").write_bytes(raw(900))
    (tmp_path / "m_700.tif").write_bytes(raw(2000))
    ws = opened(tmp_path / "M_800.TIF")
    offer = ws.second_channel_offer
    assert offer is not None and offer.name == "m_700.tif" and not offer.this_is_red   # the name as it is on the disk
    ws.add_second_channel()
    assert ws.second_channel_offer is None and ws.problem is None
    p = ws.project
    assert len(p.strips) == 2 and p.strips[0].image == "m_700.tif" and ws.active_strip == 2
    assert p.strips[1].overlay.red == "m_700.tif" and p.strips[1].overlay.green == "M_800.TIF"
    assert ws.contrast_channel == "red"
    assert p.strips[0].shift == 0 and p.strips[0].scale == 1 and ws.align_note is None   # exactly under: no Auto-align
    assert ws.undo.count() == 1 and ws.undo.undoText() == "Add Overlay"
    ws.undo.undo()
    assert not ws.project.strips and ws.active_strip is None
    # the same from the 700 side: this gel is red
    (tmp_path / "Q_700.tif").write_bytes(raw(2000))
    (tmp_path / "Q_800.tif").write_bytes(raw(900))
    ws = opened(tmp_path / "Q_700.tif")
    assert ws.second_channel_offer.name == "Q_800.tif" and ws.second_channel_offer.this_is_red
    ws.add_second_channel()
    o = ws.project.strips[1].overlay
    assert o.red == "Q_700.tif" and o.green == "Q_800.tif"


def test_nothing_is_offered_when_the_other_file_is_missing_or_different(app, tmp_path):
    (tmp_path / "A_700.tif").write_bytes(raw(900))
    (tmp_path / "B_700.tif").write_bytes(raw(900))
    (tmp_path / "B_800.tif").write_bytes(raw(900, 40, 32))   # another size
    (tmp_path / "D_700.tif").write_bytes(raw(900))
    (tmp_path / "D_800.tif").write_bytes(b"not an image")
    (tmp_path / "E_700.tif").write_bytes(raw(900))
    (tmp_path / "E_800.png").write_bytes(scan800(48, 32))   # not the same file name
    for name in ("A_700.tif", "B_700.tif", "D_700.tif", "E_700.tif"):
        ws = opened(tmp_path / name)
        assert ws.second_channel_offer is None and ws.problem is None, name
    # a partner that is not a raw scan
    (tmp_path / "F_700.tif").write_bytes(raw(900))
    import tifffile
    tifffile.imwrite(str(tmp_path / "F_800.tif"), np.zeros((32, 48), dtype=np.uint16))
    assert opened(tmp_path / "F_700.tif").second_channel_offer is None
    # a colour partner
    (tmp_path / "G_700.tif").write_bytes(raw(900))
    tifffile.imwrite(str(tmp_path / "G_800.tif"), np.zeros((32, 48, 3), dtype=np.float16), photometric="rgb")
    assert opened(tmp_path / "G_700.tif").second_channel_offer is None
    # not a raw scan itself: not even looked for
    (tmp_path / "c_700.png").write_bytes(scan700())
    (tmp_path / "c_800.png").write_bytes(scan800())
    ws = Workspace(GelPackage.create_from(tmp_path / "c_700.png"))
    ws.look_for_second_channel(tmp_path / "c_700.png")
    QThreadPool.globalInstance().waitForDone()
    settle()
    assert ws.second_channel_offer is None


def test_the_offer_is_only_made_while_the_project_is_the_one_gel(app, tmp_path):
    (tmp_path / "M_700.tif").write_bytes(raw(2000))
    (tmp_path / "M_800.tif").write_bytes(raw(900))
    ws = Workspace(GelPackage.create_from(tmp_path / "M_700.tif"))
    ws.look_for_second_channel(tmp_path / "M_700.tif")
    QThreadPool.globalInstance().waitForDone()
    ws.add_gel(scan800(48, 32), "other.png")   # before the answer has come in
    settle()
    assert ws.second_channel_offer is None


def test_a_failed_add_both_says_which_file_and_why(app, tmp_path):
    ws = Workspace(GelPackage.create_from(_write(tmp_path / "M_700.tif", raw(2000))))
    ws.second_channel_offer = SecondChannelOffer("M_800.tif", b"not an image", True)
    assert ws.add_second_channel() is None
    title, message = ws.problem
    assert title == "Can't add the gel" and message.startswith("M_800.tif: ") and len(message) > len("M_800.tif: ")
    assert not ws.project.strips and ws.undo.count() == 0 and ws.second_channel_offer is None


def _write(path: Path, data: bytes) -> Path:
    path.write_bytes(data)
    return path


def test_the_window_asks_once_and_add_both_does_it(app, tmp_path, monkeypatch):
    (tmp_path / "W_700.tif").write_bytes(raw(2000))
    (tmp_path / "W_800.tif").write_bytes(raw(900))
    asked = []

    def answer(label):
        def exec_(box):
            asked.append((box.text(), box.informativeText(), [b.text() for b in box.buttons()]))
            next(b for b in box.buttons() if b.text() == label).click()
        return exec_
    monkeypatch.setattr(MessageDialog, "exec", answer("Not Now"))
    ctl = Controller(app)
    w = show(ctl, GelPackage.create_from(tmp_path / "W_700.tif"))
    try:
        w.ws.look_for_second_channel(tmp_path / "W_700.tif")
        QThreadPool.globalInstance().waitForDone()
        settle()
        assert asked == [("Add the second channel?", "This scan has a second channel, W_800.tif. Add it and a color overlay?",
                          ["Add Both", "Not Now"])]
        assert w.ws.second_channel_offer is None and not w.ws.project.strips
        monkeypatch.setattr(MessageDialog, "exec", answer("Add Both"))
        w.ws.look_for_second_channel(tmp_path / "W_700.tif")
        QThreadPool.globalInstance().waitForDone()
        settle()
        assert len(asked) == 2 and len(w.ws.project.strips) == 2 and w.ws.project.strips[1].overlay is not None
    finally:
        close(w)


def test_a_new_window_from_a_file_looks_but_a_project_opened_does_not(app, tmp_path, monkeypatch):
    (tmp_path / "N_700.tif").write_bytes(raw(2000))
    (tmp_path / "N_800.tif").write_bytes(raw(900))
    asked = []
    monkeypatch.setattr(MessageDialog, "exec", lambda box: asked.append(box.text()) or box.buttons()[-1].click())
    ctl = Controller(app)
    ctl.open_path(tmp_path / "N_700.tif")
    QThreadPool.globalInstance().waitForDone()
    settle()
    assert asked == ["Add the second channel?"]
    w = ctl.windows[0]
    folder = tmp_path / "saved.gelscribe"
    w.ws.save_to(folder)
    asked.clear()
    close(w)
    ctl.open_path(folder)
    QThreadPool.globalInstance().waitForDone()
    settle()
    assert asked == []
    close(ctl.windows[0])


def test_keep_original_pixels_cards_never_overlap_after_a_rebuild(app):
    """Gels added while a gel's caption is showing rebuild the cards in Original image. The old cards must be gone at once, not
    left on screen (scheduled for deletion only) under the new ones, and each card is as tall as its content."""
    from PySide6.QtWidgets import QFrame
    from gelscribe.app.figure_panel import _KeepRows
    w = show(Controller(app), GelPackage.create(scan700(), "S_700.png"))
    try:
        w.inspector.panels["figure"].cards["pixels"].set_open(True)
        for count in (2, 3, 4):
            w.ws.choose_gel(None)
            settle()
            w.ws.add_gel(scan800(), f"S_{count}.png")
            settle()
            keep = w.inspector.panels["figure"].findChildren(_KeepRows)[0]
            cards = [c for c in keep.findChildren(QFrame) if c.property("card")]
            assert len(cards) == len(keep.rows) == count   # no stale card from the last build
            for r, nxt in zip(keep.rows, keep.rows[1:] + [None]):
                c = r["card"]
                need = c.layout().totalHeightForWidth(c.width())
                assert c.height() >= max(need, c.layout().totalMinimumSize().height())
                if nxt is not None:
                    assert c.geometry().bottom() < nxt["card"].geometry().top()
    finally:
        close(w)
