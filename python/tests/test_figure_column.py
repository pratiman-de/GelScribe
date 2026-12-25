"""Several figures in the window: the column, its commands as undo steps, small pictures, copying and pasting a figure, Export All, and each
gel laid out, exported and copied on its own."""

import pytest

from PySide6.QtCore import QMimeData, Qt
from PySide6.QtGui import QGuiApplication
from PySide6.QtTest import QTest

from bench import figure, scan, settle
from kit import make_zip, raw_scan
from test_app import app   # noqa: F401 (fixture)
from test_app_fixes import boxes   # noqa: F401 (fixture)
from test_workspace_audit import bench, fresh_settings, workspace   # noqa: F401 (fixtures)

from gelscribe.app.workspace import Workspace
from gelscribe.core import ops
from gelscribe.core.figures import CLIP_MIME, read_clip
from gelscribe.core.model import LadderBand, PixelRect


def until(done, seconds=20):
    for _ in range(seconds * 50):
        if done():
            return
        QTest.qWait(20)
    raise AssertionError("it never came")


K, CTRL = Qt.Key, Qt.KeyboardModifier.ControlModifier


def titled(title, *seeds, **k):
    pkg = figure(*seeds, **k)
    pkg.project.title = title
    return pkg


def three():
    return workspace(titled("one", 1, 4), titled("two", 2), titled("three", 3))


def names(ws):
    return ws.figures.names


@pytest.fixture(autouse=True)
def clean_clipboard(app):
    QGuiApplication.clipboard().clear()
    yield
    QGuiApplication.clipboard().clear()


# ---------------------------------------------------------------------------------------------------- figures


def test_the_column_is_hidden_for_one_figure_and_shown_for_several(bench):
    b = bench(figure(1))
    assert not b.w.figures.isVisible() and b.ws.figure_place_text is None
    b = bench(figure(1), figure(2))
    assert b.w.figures.isVisible() and b.ws.figure_place_text == "Figure 1 of 2"
    b.ws.show_figures(False)   # the user's choice holds
    b.ws.select_figure(2)
    settle()
    assert not b.w.figures.isVisible() and b.ws.figure_place_text == "Figure 2 of 2"


def test_choosing_a_figure_starts_the_view_over_and_is_no_undo_step(app):
    ws = three()
    ws.choose_gel(1)
    ws.set_tool("ladder")
    fits = []
    ws.zoom_request.connect(fits.append)
    ws.select_figure(2)
    assert ws.current_figure == 2 and ws.project.title == "two" and ws.shown_layout is not None
    assert ws.active_strip is None and fits == ["fit"] and ws.tool == "ladder" and ws.selection is None and not ws.undo.canUndo()
    ws.select_figure(1)
    assert len(ws.project.strips) == 1 and ws.strip_working(1) is not None


def test_an_edit_in_one_figure_leaves_the_others_and_undo_goes_back_to_it(app):
    ws = three()
    before = [p.to_json() for p in ws.figures.figures]
    ws.select_figure(2)
    ws.edit("Title", lambda p: setattr(p, "title", "Protein X"))
    ws.add_tick(50, 40)
    now = [p.to_json() for p in ws.figures.figures]
    assert (now[0], now[2]) == (before[0], before[2]) and now[1] != before[1]
    ws.select_figure(1)
    ws.undo.undo()
    ws.undo.undo()
    assert ws.current_figure == 2 and ws.project.to_json() == before[1]
    ws.select_figure(3)
    ws.undo.redo()
    assert ws.current_figure == 2 and ws.project.title == "Protein X"


def test_add_duplicate_rename_move_and_delete_are_undo_steps(app, tmp_path):
    ws = workspace(titled("one", 1, 4))
    (tmp_path / "P1 scan.png").write_bytes(scan(5, 260))
    assert ws.add_figure_from(tmp_path / "P1 scan.png") == 2
    assert ws.undo.undoText() == "Add Figure" and (ws.current_figure, ws.figure_count, ws.shows_figures) == (2, 2, True)
    assert ws.project.image == "P1 scan.png" and names(ws) == ["one", "P1 scan"] and (ws.tool, ws.inspector_tab) == ("select", "figure")
    ws.duplicate_figure()
    assert ws.undo.undoText() == "Duplicate Figure" and ws.current_figure == 3 and ws.figure_name(3) == "P1 scan copy"
    assert len(ws.figures.images) == 3   # the copy uses the same file
    ws.rename_figure(1, "Blot A")
    assert ws.undo.undoText() == "Rename Figure" and ws.current_figure == 3 and ws.figure_name(1) == "Blot A"
    ws.select_figure(1)
    ws.move_figure(1, 3)
    assert ws.undo.undoText() == "Move Figure" and names(ws) == ["P1 scan", "P1 scan copy", "Blot A"] and ws.current_figure == 3
    ws.select_figure(1)
    ws.delete_figure()
    assert ws.undo.undoText() == "Delete Figure" and names(ws) == ["P1 scan copy", "Blot A"] and ws.current_figure == 1
    ws.undo.undo()   # it comes back, chosen
    assert names(ws) == ["P1 scan", "P1 scan copy", "Blot A"] and ws.current_figure == 1
    ws.undo.undo()
    assert names(ws) == ["Blot A", "P1 scan", "P1 scan copy"]
    ws.undo.undo()
    assert ws.figure_name(1) == "one"   # its title again
    ws.undo.undo()
    ws.undo.undo()
    assert ws.figure_count == 1 and ws.project.image == "g1.png" and sorted(ws.figures.images) == ["g1.png", "g4.png"]
    ws.undo.redo()
    assert ws.current_figure == 2 and ws.project.image == "P1 scan.png"
    ws.delete_figure(2)
    n = ws.undo.index()
    ws.delete_figure(1)   # the last figure can't go
    assert ws.figure_count == 1 and ws.undo.index() == n


def test_a_gel_shares_the_scan_another_figure_has(app):
    ws = three()
    ws.select_figure(2)
    ws.add_gel(scan(4), "again.png")   # figure 1's g4.png
    assert ws.project.strips[-1].image == "g4.png" and len(ws.figures.images) == 4
    ws.remove_active_gel()
    ws.select_figure(1)
    assert ws.strip_working(1) is not None


def test_small_pictures_are_made_kept_and_made_again_after_an_edit(app):
    ws = workspace(titled("one", 1, 4), titled("two", 2))
    ws.show_figures(True)
    ids = list(ws.figure_ids)
    until(lambda: all(i in ws.thumbnails for i in ids) and not ws._thumb_running)
    first, second = ws.thumbnails[ids[0]], ws.thumbnails[ids[1]]
    assert first is not None and second is not None
    ws.select_figure(2), ws.select_figure(1)
    QTest.qWait(500)
    assert ws.thumbnails[ids[0]] is first and ws.thumbnails[ids[1]] is second   # nothing changed: nothing made again
    ws.edit("Title", lambda p: setattr(p, "title", "A much longer title for the figure"))
    until(lambda: ws.thumbnails[ids[0]] is not first)
    assert ws.thumbnails[ids[1]] is second
    third = ws.thumbnails[ids[0]]
    ws.show_figures(False)
    ws.edit("Title", lambda p: setattr(p, "title", "Another"))
    QTest.qWait(600)
    assert ws.thumbnails[ids[0]] is third   # hidden: nothing is made


def test_a_row_keeps_its_height_when_its_picture_comes_or_changes_shape(bench):
    b = bench(figure(1), figure(2))
    row, uid = b.w.figures.rows[0], b.ws.figure_ids[0]
    b.ws.thumbnails.clear()
    b.w.figures.refresh()
    settle()
    empty = row.height()
    b.ws._thumb_from.clear()
    b.ws.refresh_thumbnails()
    until(lambda: b.ws.thumbnails.get(uid) is not None)
    settle()
    assert row.height() == empty
    made = b.ws.thumbnails[uid]
    b.ws.edit("Crop", lambda p: setattr(p, "crop", PixelRect(0, 60, 240, 80)))
    until(lambda: b.ws.thumbnails.get(uid) is not made)
    settle()
    assert row.height() == empty


def test_the_columns_keys_menus_and_rename_field(bench):
    b = bench(titled("one", 1), titled("two", 2), titled("three", 3))
    c, ws = b.w.figures, b.ws
    c.setFocus()
    QTest.keyClick(c, K.Key_Down)
    assert ws.current_figure == 2
    QTest.keyClick(c, K.Key_Down), QTest.keyClick(c, K.Key_Down)
    assert ws.current_figure == 3   # and no further
    m = c.row_menu(1)
    assert [a.text() for a in m.actions() if not a.isSeparator()] == ["Add Gel…", "New Figure…", "Duplicate Figure", "Rename Figure", "Copy Figure",
                                                                     "Paste Figure", "Delete Figure"]
    assert not next(a for a in m.actions() if a.text() == "Paste Figure").isEnabled()
    next(a for a in m.actions() if a.text() == "Copy Figure").trigger()   # the row's figure, whichever was chosen
    assert ws.current_figure == 1 and read_clip(bytes(QGuiApplication.clipboard().mimeData().data(CLIP_MIME)))[1] == "one"
    assert next(a for a in c.row_menu(1).actions() if a.text() == "Paste Figure").isEnabled()
    c.rename(2)
    f = c.rows[1].field
    assert f.isVisible() and f.selectedText() == "two"
    QTest.keyClicks(f, "Input")
    QTest.keyClick(f, K.Key_Return)
    settle()
    assert ws.figure_name(2) == "Input" and not f.isVisible() and ws.undo.undoText() == "Rename Figure"
    n = ws.undo.index()
    c.rename(2)
    QTest.keyClicks(f, "x")
    QTest.keyClick(f, K.Key_Escape)
    settle()
    assert ws.figure_name(2) == "Input" and ws.undo.index() == n and not f.isVisible()


# ---------------------------------------------------------------------------------------------------- Export All


def test_export_all_writes_one_set_per_figure(app, tmp_path):
    ws = three()
    ws.rename_figure(2, "A/B")
    ws.rename_figure(3, "a:b")
    ws.folder = tmp_path / "P.gelscribe"
    out = tmp_path / "out"
    written, problems = ws.export_all(out, ["pdf", "png"])
    assert problems == [] and len(written) == 6
    assert sorted(f.name for f in out.iterdir()) == ["P - A-B.pdf", "P - A-B.png", "P - a-b (2).pdf", "P - a-b (2).png", "P - one.pdf", "P - one.png"]
    for n, stem in enumerate(["one", "A-B", "a-b (2)"], 1):   # each is its own figure, as its own Export writes it
        ws.select_figure(n)
        assert (out / f"P - {stem}.png").read_bytes() == ws.export_bytes("png")
    ws.folder = None
    assert ws.export_all_targets(out, ["pdf"])[0][2].name == "Untitled - one.pdf"


def test_export_all_never_writes_over_an_original(app, tmp_path):
    ws = workspace(titled("one", 1))
    target = tmp_path / "Untitled - one.png"
    target.write_bytes(scan(1))
    written, problems = ws.export_all(tmp_path, ["png", "svg"])
    assert [f.name for f in written] == ["Untitled - one.svg"] and target.read_bytes() == scan(1)
    assert problems == ["Figure 1 (one): won't write over Untitled - one.png: it's an original image"]


def test_a_zip_becomes_a_figure_and_its_other_channel_is_offered(app, tmp_path, boxes):
    ws = workspace(titled("one", 1))
    before = ws.project.to_json()
    c700, c800 = raw_scan(900), raw_scan(300)
    (tmp_path / "Blot 7.zip").write_bytes(make_zip([("Blot 7/Blot 7_700.TIF", c700), ("Blot 7/Blot 7_800.TIF", c800)]))
    assert ws.add_figure_from(tmp_path / "Blot 7.zip") == 2
    assert ws.project.image == "Blot 7_700.TIF" and ws.image_data == c700 and not ws.project.strips
    until(lambda: ws.second_channel_offer is not None)
    ws.add_second_channel()
    assert len(ws.project.strips) == 2 and ws.project.strips[1].overlay.red == "Blot 7_700.TIF"
    assert ws.figures.figures[0].to_json() == before
    (tmp_path / "notes.zip").write_bytes(make_zip([("notes.txt", b"n")]))
    told = []
    ws.problem_raised.connect(lambda *a: told.append(a))
    assert ws.add_figure_from(tmp_path / "notes.zip") is None and ws.figure_count == 2
    assert told == [("Can't add the figure", "notes.zip: This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF.")]


# ---------------------------------------------------------------------------------------------------- the clipboard


def clip():
    return read_clip(bytes(QGuiApplication.clipboard().mimeData().data(CLIP_MIME)))


def test_copy_puts_the_figure_and_its_picture_on_the_clipboard(app):
    ws = three()
    QGuiApplication.clipboard().setText("old text")
    assert not ws.clipboard_has_figure() and ws.copy_figure() and ws.clipboard_has_figure()
    mime = QGuiApplication.clipboard().mimeData()
    assert mime.hasImage() and not mime.hasText() and bytes(mime.data("application/pdf"))[:4] == b"%PDF"
    pkg, name = clip()
    assert name == "one" and pkg.project.to_json() == ws.project.to_json()
    assert pkg.image_data == ws.figures.images["g1.png"] and pkg.strip_images["g4.png"] == ws.figures.images["g4.png"]
    ws.select_figure(2)
    ws.copy_figure()
    assert clip()[0].project.image == "g2.png"


def test_a_pasted_figure_brings_its_images_and_name(app):
    named = titled("one", 1, 4)
    named.project.figure_name = "P1 blot"
    source = workspace(named)
    pkg = titled("mine", 5, 4)   # shares a gel's bytes, and another file has the name of one of the pasted ones
    pkg.project.image = "g1.png"
    ws = workspace(pkg)
    source.copy_figure()
    assert ws.paste_figure() == 2
    assert ws.undo.undoText() == "Paste Figure" and ws.current_figure == 2 and ws.shows_figures and ws.figure_name(2) == "P1 blot"
    p = ws.project
    assert p.image != "g1.png" and ws.figures.images[p.image] == scan(1) and p.strips[0].image == "g4.png"
    assert len(ws.figures.images) == 3 and p.rows == source.project.rows and ws.changed_figure_warnings == []
    ws.undo.undo()
    assert ws.figure_count == 1 and len(ws.figures.images) == 2
    ws.undo.redo()
    assert ws.current_figure == 2 and ws.figure_name(2) == "P1 blot"


def test_a_pasted_figure_is_named_by_its_title_or_its_place_again(app):
    source = workspace(titled("titled", 2), titled(None, 3))
    ws = workspace(titled("one", 1))
    source.copy_figure()
    ws.paste_figure()
    assert ws.figure_name(2) == "titled" and ws.project.figure_name is None
    source.select_figure(2)
    assert source.figure_name(2) == "Figure 2"
    source.copy_figure()
    ws.paste_figure()
    assert ws.figure_name(3) == "Figure 3" and ws.project.figure_name is None


def test_pasting_into_its_own_project_shares_the_files(app):
    ws = three()
    files = dict(ws.figures.images)
    ws.copy_figure()
    assert ws.paste_figure() == 4 and ws.figures.images == files and ws.project.rows == ws.figures.figures[0].rows


def test_pasting_into_an_empty_window_starts_the_project(app):
    named = titled("one", 1, 4)
    named.project.figure_name = "Protein X"
    workspace(named).copy_figure()
    ws = Workspace()
    assert not ws.has_image and not ws.copy_figure()
    ws.paste_figure()
    assert ws.has_image and ws.figure_count == 1 and ws.figure_name(1) == "Protein X" and len(ws.project.strips) == 1
    assert ws.undo.undoText() == "Paste Figure"
    ws.undo.undo()
    assert not ws.has_image


def test_a_clipboard_without_a_figure_is_said_and_changes_nothing(app):
    ws = workspace(titled("one", 1))
    told = []
    ws.problem_raised.connect(lambda *a: told.append(a))
    said = ("Can't paste the figure", "The clipboard doesn't hold a GelScribe figure.")
    assert ws.paste_figure() is None
    mime = QMimeData()
    mime.setData(CLIP_MIME, b"not a figure")
    QGuiApplication.clipboard().setMimeData(mime)
    assert ws.clipboard_has_figure() and ws.paste_figure() is None   # what is in it is looked at on paste
    assert told == [said, said] and ws.figure_count == 1 and not ws.undo.canUndo()


def test_copy_and_paste_go_to_the_text_field_or_the_figure(bench):
    b = bench(titled("one", 1))
    b.canvas.setFocus()
    QTest.keyClick(b.canvas, K.Key_C, CTRL)
    settle()
    assert b.ws.clipboard_has_figure()
    QTest.keyClick(b.canvas, K.Key_V, CTRL)
    settle()
    assert b.ws.figure_count == 2
    b.ws.set_tab("labels")
    settle()
    f = b.w.inspector.panels["labels"].title
    f.setFocus()
    f.selectAll()
    QTest.keyClick(f, K.Key_C, CTRL)
    settle()
    assert QGuiApplication.clipboard().text() == "one" and not b.ws.clipboard_has_figure()
    QTest.keyClick(f, K.Key_End)
    QTest.keyClick(f, K.Key_V, CTRL)
    settle()
    assert f.text() == "oneone" and b.ws.figure_count == 2
    b.w.figures.setFocus()   # the column copies figures
    QTest.keyClick(b.w.figures, K.Key_C, CTRL)
    settle()
    assert b.ws.clipboard_has_figure()


# ---------------------------------------------------------------------------------------------------- a gel on its own


def test_a_gels_view_is_the_one_gel_figure_its_export_gives(app):
    ws = three()
    ws.edit("ticks", lambda p: p.ladder.bands.append(LadderBand(y=60, size=70, strip=1)))
    whole = {f: ws.export_bytes(f) for f in ("png", "tiff", "svg")}
    size = ws.shown_layout.size
    assert (ws.export_subject, ws.export_title("PDF"), ws.copy_title, ws.export_base_name) == (None, "PDF…", "Copy Figure", "one")
    ws.show_gel(1)
    assert (ws.export_title("PDF"), ws.copy_title, ws.export_base_name) == ("Export Gel 2 as PDF…", "Copy Gel 2", "one - Gel 2")
    texts = [t.string for t in ws.shown_layout.texts]
    assert {"one", "kDa", "a", "b", "c", "d", "70"} <= set(texts) and ws.shown_layout.size[1] < size[1]
    fig = ws.exported_figure()
    assert fig.layout.size == ws.shown_layout.size and [t.string for t in fig.layout.texts] == texts
    for f, data in whole.items():
        assert ws.export_bytes(f) not in (data, b"")
    ws.show_gel(None)
    assert ws.export_base_name == "one - Gel 1"
    ws.show_figure()
    assert {f: ws.export_bytes(f) for f in whole} == whole


def test_copying_a_gel_on_view_gives_a_one_gel_figure(app):
    ws = three()
    ws.show_gel(1)
    ws.copy_figure()
    pkg, name = clip()
    assert name == "one - Gel 2" and pkg.project.image == "g4.png" and not pkg.project.strips and pkg.image_data == scan(4)
    assert pkg.project.rows == ws.project.rows and pkg.project.title == "one"
    other = workspace(titled("x", 5))
    assert other.paste_figure() == 2 and other.figure_name(2) == "one - Gel 2"
    ws.copy_figure(whole=True)   # the column copies figures, and the canvas then shows it
    assert not ws.shows_gel and len(clip()[0].project.strips) == 1
