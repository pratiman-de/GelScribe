"""The Measure tool on the canvas and in the inspector: the same cases as the Mac app's `MeasureTool` suite (a click boxes the band
under it, a drag draws a box, boxes move, resize and go, on whichever gel is under the pointer; the table's numbers and CSV), on
the example images in docs/. Driven with mouse and key events on a window that is never shown (offscreen)."""
import copy
from pathlib import Path

import pytest
from PySide6.QtCore import QEvent, QPoint, Qt
from PySide6.QtGui import QMouseEvent
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

QApplication.instance() or QApplication([])   # before anything draws

from test_app import NO, app, click, close, drag, settle, show   # noqa: F401 (fixtures)

from gelscribe.app import keys
from gelscribe.app.main import Controller
from gelscribe.app.measure import tabbed, whole
from gelscribe.app.workspace import TOOLS
from gelscribe.core import ops
from gelscribe.core.model import PixelRect
from gelscribe.core.package import GelPackage

DOCS = Path(__file__).resolve().parents[2] / "docs"
pytestmark = pytest.mark.skipif(not (DOCS / "example-blot.png").exists() or not (DOCS / "bottom-piece.png").exists(),
                                reason="needs the example images in docs/")
ALT = Qt.KeyboardModifier.AltModifier


class Bench:
    """A window on one or more of the docs/ images, with the Measure tool on."""

    def __init__(self, app, images, side_by_side=False):
        pkg = GelPackage.create((DOCS / images[0]).read_bytes(), images[0])
        for name in images[1:]:
            pkg.add_strip((DOCS / name).read_bytes(), name)
        self.w = show(Controller(app), pkg)
        self.ws, self.canvas = self.w.ws, self.w.canvas
        if side_by_side:
            self.ws.set_arrangement("side_by_side")
        self.ws.set_tool("measure")
        self.canvas.fit()
        settle()

    def point(self, x, y, gel=None) -> QPoint:
        """Gel `gel`'s own pixel (x, y), where the figure shows it on the canvas."""
        f = self.ws.shown_stack.piece(gel).to_figure(x, y)
        p = self.canvas.px_view(*f)
        return QPoint(round(p.x()), round(p.y()))

    def point_in_gel_view(self, x, y) -> QPoint:
        ws = self.w.ws
        p = self.canvas.px_view(*ws.shown_stack.piece(ws.active_strip).to_figure(x, y))
        return QPoint(round(p.x()), round(p.y()))

    def click(self, pt, mod=NO):
        click(self.w, pt, mod)

    def drag(self, a, b):
        drag(self.w, a, b)

    @property
    def boxes(self):
        return self.ws.project.measure.boxes

    @property
    def undo_name(self) -> str:
        return self.ws.undo.undoText()

    def draws_box_colour_at(self, pt) -> bool:
        """The canvas drawn into a picture (nothing goes on screen), and whether it has the box colour within a few pixels of pt."""
        img = self.canvas.grab().toImage()
        k = img.devicePixelRatio()
        for dy in range(-3, 4):
            for dx in range(-3, 4):
                x, y = round(pt.x() * k) + dx, round(pt.y() * k) + dy
                if 0 <= x < img.width() and 0 <= y < img.height():
                    c = img.pixelColor(x, y)
                    if c.green() > c.red() + 51 and c.green() > c.blue() + 38:
                        return True
        return False

    def strongest(self, gel=None):
        """The strongest point of gel `gel`'s signal map inside the rows and columns the figure shows: a band, wherever the picture has it."""
        dark = self.ws.dark if gel is None else self.ws._strip(gel, "dark")
        q = self.ws.shown_stack.piece(gel)
        y0, y1, x0, x1 = int(q.source_top) + 20, int(q.source_bottom) - 20, int(q.source_left) + 20, int(q.source_right) - 20
        sub = dark[y0:y1, x0:x1]
        j, i = divmod(int(sub.argmax()), sub.shape[1])
        return float(x0 + i), float(y0 + j)

    def close(self):
        close(self.w)


@pytest.fixture
def bench(app):
    made = []

    def make(images, side_by_side=False) -> Bench:
        b = Bench(app, images, side_by_side)
        made.append(b)
        return b
    yield make
    for b in made:
        b.close()


def holds(r, x, y):
    return r.x0 <= x < r.x1 and r.y0 <= y < r.y1


def near(a, b, slack=4):   # the canvas is zoomed out, so a view point is a few gel pixels
    return all(abs(p - q) <= slack for p, q in ((a.x0, b.x0), (a.y0, b.y0), (a.x1, b.x1), (a.y1, b.y1)))


def test_a_click_on_a_band_adds_a_found_box_with_a_signal(bench):
    b = bench(["example-blot.png"])
    assert b.ws.inspector_tab == "measure" and keys.store().text("tool:measure") == "M"
    b.click(b.point(1625, 637))   # a strong band
    bx = b.boxes
    assert len(bx) == 1 and bx[0].source == "found" and bx[0].strip is None and holds(bx[0].rect, 1625, 637)
    assert b.ws.selection == ("box", 0) and b.ws.measure_note is None and b.undo_name == "Add Band Box"
    b.click(b.point(335, 670))   # and a faint one
    assert len(b.boxes) == 2 and b.boxes[1].source == "found" and holds(b.boxes[1].rect, 335, 670)
    rows = b.ws.measurements
    assert len(rows) == 2 and rows[0].signal > 0 and rows[1].signal > 0 and rows[0].signal > rows[1].signal
    assert rows[0].area == int(b.boxes[0].rect.width * b.boxes[0].rect.height)
    for box in b.boxes:   # whole pixels, inside the gel
        r = box.rect
        assert r.x0 == round(r.x0) and r.y1 == round(r.y1) and r.x0 >= 0 and r.y0 >= 0 and r.x1 <= 1816 and r.y1 <= 1312
    b.ws.undo.undo()
    assert len(b.boxes) == 1
    b.ws.undo.undo()
    assert not b.boxes
    b.ws.undo.redo()
    assert len(b.boxes) == 1 and b.boxes[0].source == "found"


def test_a_click_where_there_is_no_band_adds_nothing_and_says_so(bench):
    b = bench(["example-blot.png"])
    dark = b.ws.dark
    spot = None   # a place the band finder has nothing to say about, and none of the places a pixel or two off either
    for y in range(60, dark.shape[0] - 60, 50):
        for x in range(60, dark.shape[1] - 60, 50):
            if all(ops.propose_box(dark, x + dx, y + dy, None) is None for dx in (-6, 0, 6) for dy in (-6, 0, 6)):
                spot = (x, y)
                break
        if spot:
            break
    assert spot, "the band finder finds a band everywhere in the example picture"
    n = b.ws.undo.count()
    b.click(b.point(*spot))
    assert not b.boxes and b.ws.measure_note == "No band found there. Drag to draw a box."
    assert b.ws.undo.count() == n   # nothing was added, so no step was made
    assert b.w.inspector.panels["measure"].note.text() == "No band found there. Drag to draw a box."
    b.click(b.point(1625, 637))   # the next click that finds a band clears the note
    assert len(b.boxes) == 1 and b.ws.measure_note is None


def test_a_drag_on_empty_gel_draws_a_box_by_hand(bench):
    b = bench(["example-blot.png"])
    b.drag(b.point(900, 100), b.point(960, 140))
    assert len(b.boxes) == 1 and b.boxes[0].source is None and near(b.boxes[0].rect, PixelRect(900, 100, 960, 140))
    assert b.ws.selection == ("box", 0) and b.undo_name == "Draw Band Box"
    b.drag(b.point(1700, 1200), b.point(2400, 1900))   # past the corner of the gel: the box stops at its edge
    assert len(b.boxes) == 2 and b.boxes[1].rect.x1 == 1816 and b.boxes[1].rect.y1 == 1312 and abs(b.boxes[1].rect.x0 - 1700) <= 6
    b.ws.undo.undo()
    b.ws.undo.undo()   # each drag was one step
    assert not b.boxes


def test_a_box_moves_resizes_and_is_the_users_own_afterwards(bench):
    b = bench(["example-blot.png"])
    b.click(b.point(1625, 637))
    found = copy.deepcopy(b.boxes[0])
    r = found.rect
    cx, cy = (r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2
    b.click(b.point(cx, cy))   # a click on it selects it and changes nothing
    assert b.boxes[0] == found and b.ws.selection == ("box", 0)

    b.drag(b.point(cx, cy), b.point(cx + 50, cy + 30))   # dragged by its middle: it moves, the same size
    moved = b.boxes[0].rect
    assert near(moved, PixelRect(r.x0 + 50, r.y0 + 30, r.x1 + 50, r.y1 + 30), 6)
    assert moved.width == r.width and moved.height == r.height and b.boxes[0].source is None and b.undo_name == "Move Band Box"
    b.ws.undo.undo()   # one step, and it is the finder's proposal again
    assert b.boxes[0] == found
    b.ws.undo.redo()
    assert b.boxes[0].rect == moved and b.boxes[0].source is None

    b.ws.undo.undo()
    b.click(b.point(cx, cy))
    b.drag(b.point(r.x1, cy), b.point(r.x1 + 20, cy))   # the right edge's handle
    wide = b.boxes[0].rect
    assert abs(wide.x1 - (r.x1 + 20)) <= 6 and wide.x0 == r.x0 and wide.y0 == r.y0 and wide.y1 == r.y1
    assert b.boxes[0].source is None and b.undo_name == "Resize Band Box"
    b.drag(b.point(wide.x0, wide.y0), b.point(wide.x0 - 10, wide.y0 - 6))   # the top left corner's
    tall = b.boxes[0].rect
    assert abs(tall.x0 - (wide.x0 - 10)) <= 6 and abs(tall.y0 - (wide.y0 - 6)) <= 6 and tall.x1 == wide.x1 and tall.y1 == wide.y1
    b.ws.undo.undo()
    assert b.boxes[0].rect == wide
    assert len(b.boxes) == 1   # none of this made another box


def test_alt_click_and_the_delete_key_remove_a_box(bench):
    b = bench(["example-blot.png"])
    b.click(b.point(1625, 637))
    b.drag(b.point(900, 100), b.point(960, 140))
    assert len(b.boxes) == 2
    b.click(b.point(930, 120), ALT)
    assert len(b.boxes) == 1 and b.boxes[0].source == "found" and b.undo_name == "Delete Band Box"
    b.ws.undo.undo()
    assert len(b.boxes) == 2

    b.click(b.point(930, 120))   # selected, then Delete
    assert b.ws.selection == ("box", 1)
    QTest.keyClick(b.canvas, Qt.Key.Key_Delete)
    assert len(b.boxes) == 1 and b.boxes[0].source == "found" and b.ws.selection is None

    b.click(b.point(1625, 637))
    assert b.ws.selection == ("box", 0)
    QTest.keyClick(b.canvas, Qt.Key.Key_Right)   # the arrow keys nudge it a pixel (Shift: ten), one undo step each
    assert b.undo_name == "Nudge Band Box" and b.boxes[0].source is None
    moved = b.boxes[0].rect
    QTest.keyClick(b.canvas, Qt.Key.Key_Down, Qt.KeyboardModifier.ShiftModifier)
    assert b.boxes[0].rect.y0 == moved.y0 + 10 and b.boxes[0].rect.x0 == moved.x0
    b.ws.set_tool("select")   # a box that isn't on the canvas isn't left selected
    assert b.ws.selection is None


def test_the_table_exports_one_row_per_box(bench, tmp_path):
    b = bench(["example-blot.png"])
    ws = b.ws
    b.click(b.point(1625, 637))
    b.click(b.point(335, 670))
    b.drag(b.point(900, 100), b.point(960, 140))
    ws.set_box_name(0, "P1, total")
    csv = ws.measurements_csv()
    lines = csv.split("\n")[:-1]
    assert len(lines) == 4 and lines[0].startswith("name,gel,lane,sample,x0,y0") and lines[1].startswith('"P1, total",')
    tsv = [l.split("\t") for l in ws.measurements_tsv().split("\n")[:-1]]
    assert len(tsv) == 4 and all(len(r) == 14 for r in tsv) and tsv[1][0] == "P1, total"   # the same cells, a tab between them
    assert tsv[1][11] == str(round(ws.measurements[0].signal))
    assert ws.measurements_file_name == "example-blot measurements.csv"
    path = tmp_path / "m.csv"
    ws.export_measurements_csv_to(path)
    assert path.read_bytes().decode("utf-8") == csv and not list(tmp_path.glob("*.part"))

    # the background settings change the numbers, one undo step each; a proposal stays marked until it is confirmed
    with_border = ws.measurements[0].signal
    ws.set_box_background("none")
    assert ws.measurements[0].signal > with_border and ws.measurements[0].background is None and b.undo_name == "Band Background"
    ws.undo.undo()
    assert ws.measurements[0].signal == with_border
    ws.set_box_border(40)
    assert ws.project.measure.border == 20
    ws.confirm_boxes()
    assert all(x.source is None for x in b.boxes) and b.undo_name == "Confirm Band Boxes"
    ws.undo.undo()
    assert len([x for x in b.boxes if x.source == "found"]) == 2
    ws.clear_boxes()
    assert not b.boxes and not ws.measurements and b.undo_name == "Clear Band Boxes"
    ws.undo.undo()
    assert len(b.boxes) == 3
    assert ws.measure_warnings == ["8-bit image: only 256 levels, so faint bands are coarse."]   # the example is an 8-bit PNG


def test_side_by_side_a_click_puts_the_box_on_the_gel_under_it(bench):
    b = bench(["top-piece.png", "bottom-piece.png"], side_by_side=True)
    x, y = b.strongest(1)
    b.click(b.point(x, y, 1))
    assert b.ws.active_strip == 1   # the click chose Gel 2
    assert len(b.boxes) == 1 and b.boxes[0].strip == 1 and b.boxes[0].source == "found" and holds(b.boxes[0].rect, x, y)
    w, h = b.ws.gel_size(1)
    assert b.boxes[0].rect.x1 <= w and b.boxes[0].rect.y1 <= h
    tx, ty = b.strongest(None)
    b.click(b.point(tx, ty, None))   # and Gel 1 takes its own
    assert b.ws.active_strip is None and len(b.boxes) == 2 and b.boxes[1].strip is None and holds(b.boxes[1].rect, tx, ty)
    r = b.boxes[0].rect
    mx, my = (r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2
    b.drag(b.point(mx, my, 1), b.point(mx + 30, my, 1))
    assert near(b.boxes[0].rect, PixelRect(r.x0 + 30, r.y0, r.x1 + 30, r.y1), 6) and b.boxes[0].strip == 1 and b.boxes[1].strip is None
    rows = b.ws.measurements
    assert len(rows) == 2 and rows[0].strip == 1 and rows[1].signal > 0
    assert len(b.ws.measurements_csv().split("\n")[:-1]) == 3
    assert b.ws.measure_warnings == ["Gel 1, Gel 2: 8-bit image: only 256 levels, so faint bands are coarse."]


def test_stacked_gels_and_a_gel_on_its_own_take_boxes_in_their_own_pixels(bench):
    b = bench(["top-piece.png", "bottom-piece.png"])
    x, y = b.strongest(1)
    b.click(b.point(x, y, 1))   # the lower gel of the stack
    assert len(b.boxes) == 1 and b.boxes[0].strip == 1 and holds(b.boxes[0].rect, x, y)
    b.ws.show_gel(1)   # that gel on its own: the box is where it was, and another goes in beside it
    b.canvas.fit()
    settle()
    assert b.ws.views_other_gel and b.ws.tool == "measure"
    r = b.boxes[0].rect
    b.click(b.point_in_gel_view((r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2))
    assert len(b.boxes) == 1 and b.ws.selection == ("box", 0)
    b.drag(b.point_in_gel_view(40, 30), b.point_in_gel_view(90, 60))
    assert len(b.boxes) == 2 and b.boxes[1].strip == 1 and b.boxes[1].source is None
    assert near(b.boxes[1].rect, PixelRect(40, 30, 90, 60), 6)
    b.ws.show_gel(None)   # the gel with the lanes on its own: the other gel's boxes aren't on it
    b.canvas.fit()
    settle()
    tx, ty = b.strongest(None)
    b.click(b.point(tx, ty, None))
    assert len(b.boxes) == 3 and b.boxes[2].strip is None and holds(b.boxes[2].rect, tx, ty)


def test_boxes_are_drawn_only_while_the_measure_tool_is_on(bench):
    b = bench(["top-piece.png", "bottom-piece.png"])
    b.drag(b.point(40, 30, 1), b.point(90, 60, 1))   # on the lower gel of the stack
    b.ws.selection = None
    b.canvas.update()
    edge = b.point(40, 45, 1)   # the middle of its left edge
    assert b.draws_box_colour_at(edge) and not b.draws_box_colour_at(b.point(65, 45, 1))   # an outline, nothing inside it
    b.ws.set_tool("select")
    assert not b.draws_box_colour_at(edge)
    b.ws.set_tool("measure")
    b.ws.show_guides = False   # boxes are guides: hidden with them
    assert not b.draws_box_colour_at(edge)
    b.ws.show_guides = True
    b.ws.show_gel(1)   # the gel on its own shows them too, where they are in its pixels
    b.canvas.fit()
    settle()
    assert b.draws_box_colour_at(b.point_in_gel_view(40, 45))
    b.ws.set_tool("ladder")
    assert not b.draws_box_colour_at(b.point_in_gel_view(40, 45))


def test_the_panel_follows_the_boxes(bench):
    b = bench(["example-blot.png"])
    ws, panel = b.ws, b.w.inspector.panels["measure"]
    panel.refresh()
    assert panel.empty.isHidden() is False and panel.export.isEnabled() is False and panel.clear.isEnabled() is False
    b.click(b.point(1625, 637))
    b.drag(b.point(900, 100), b.point(960, 140))
    panel.refresh()
    assert [r.number.text() for r in panel._rows] == ["1", "2"]
    assert panel._rows[0].number.toolTip() == "Proposed by the band finder. Check it on the gel, then confirm."
    assert "dashed" in panel._rows[0].number.styleSheet() and "dashed" not in panel._rows[1].number.styleSheet()
    assert panel._rows[0].signal.text() == whole(ws.measurements[0].signal) and panel._rows[0].lane.text() == "–"
    assert panel._rows[1].name.text() == "" and panel._rows[1].name.placeholderText() == "name"
    assert not panel.proposal_row.isHidden() and panel.confirm.text() == "Confirm all"
    assert panel.export.isEnabled() and panel.export.text() == "Export CSV…" and panel.copy.text() == "Copy"
    assert panel.background.buttons["border"].text() == "Median of border" and panel.border.value() == 3
    panel._rows[0].name.setText("P1")   # a name typed in the table is one undo step
    panel._rows[0].name.editingFinished.emit()
    assert b.boxes[0].name == "P1" and b.undo_name == "Name Band Box"
    panel.refresh()
    assert panel.reference.itemText(1) == "1  P1" and panel.reference.itemText(2) == "2" and panel.reference.itemText(0) == "None"
    assert all(r.relative.isHidden() for r in panel._rows)
    panel.reference.setCurrentIndex(1)   # Relative to box 1: every signal over its signal, view state only
    assert ws.measure_reference == 0 and not panel._rows[0].relative.isHidden() and panel._rows[0].relative.text() == "1.00"
    assert panel._rows[1].relative.text() == f"{ws.measurements[1].signal / ws.measurements[0].signal:.2f}"
    assert "Rel." == panel.head_cells["rel"].text() and not panel.head_cells["rel"].isHidden()
    assert "reference" not in ws.measurements_csv() and len(ws.measurements_csv().split("\n")[0].split(",")) == 14
    row = panel._rows[0]
    row.mousePressEvent(QMouseEvent(QEvent.Type.MouseButtonPress, row.rect().center(), row.mapToGlobal(row.rect().center()),
                                    Qt.MouseButton.LeftButton, Qt.MouseButton.LeftButton, NO))
    assert ws.selection == ("box", 0)   # a click on a row selects the box on the canvas
    ws.delete_box(0)   # the reference box is gone: back to None
    panel.refresh()
    assert ws.measure_reference is None and [r.number.text() for r in panel._rows] == ["1"]
    panel.border.setValue(7)
    assert ws.project.measure.border == 7 and b.undo_name == "Background Border"
    panel.background.buttons["none"].click()
    panel.refresh()
    assert ws.project.measure.background == "none" and panel.border_row.isHidden()
    ws.set_tool("select")
    panel.refresh()
    assert not panel.switch.isHidden() and panel.hint.isHidden()
    assert panel.switch.toolTip() == "Switches to the Measure tool (M)"
    panel.switch.click()
    assert ws.tool == "measure" and ws.inspector_tab == "measure"


def test_saturated_boxes_are_flagged_and_the_copy_is_one_cell_per_name(bench):
    b = bench(["example-blot.png"])
    ws, panel = b.ws, b.w.inspector.panels["measure"]
    # a box over the brightest and darkest part of the picture: some pixels are at the end of the scale
    ws.edit("Draw", lambda p: ops.add_box(p, PixelRect(0, 0, 1816, 1312), None, "all, of it", None, 1816, 1312))
    row = ws.measured_boxes[0]
    panel.refresh()
    assert panel._rows[0].warning.isHidden() == (row.saturated == 0)
    if row.saturated:
        assert panel._rows[0].warning.toolTip().endswith("pixels are at the end of the scale. The real signal is larger than this.")
    panel.copy_table()
    text = QApplication.clipboard().text()
    assert text == ws.measurements_tsv() and text.split("\n")[1].split("\t")[0] == "all, of it"


def test_text_helpers():
    assert whole(1234567.4) == "1,234,567" and whole(float("nan")) == "–" and whole(-1500.6) == "-1,501"
    csv = 'name,x\n"a, b",1\n"say ""hi""",2\n"two\nlines",3\n'
    assert tabbed(csv) == 'name\tx\na, b\t1\nsay "hi"\t2\ntwo lines\t3\n'


def test_measure_is_a_tool_after_names(app, bench):
    ids = [t[0] for t in TOOLS]
    assert ids.index("measure") == ids.index("names") + 1
    assert dict((t[0], t[2]) for t in TOOLS)["measure"] == "M"
    b = bench(["example-blot.png"])
    assert "measure" in b.w.tool_buttons and b.w.tool_buttons["measure"].toolTip() == "Measure (M)"
    b.ws.set_tool("names")
    assert b.w.hint_label.text() != ""
    b.ws.set_tool("measure")
    b.w.refresh()
    assert b.w.hint_label.text() == "Click a band to box it · drag to draw a box · Alt-click to delete"
    assert b.w.tool_label.text() == "Measure" and b.ws.inspector_tab == "measure"
    b.ws.set_tool("select")
    b.ws.choose_tab("measure")   # the tool follows the tab
    assert b.ws.tool == "measure"
    QTest.keyClick(b.canvas, Qt.Key.Key_N)
    assert b.ws.tool == "names"
    QTest.keyClick(b.canvas, Qt.Key.Key_M)
    assert b.ws.tool == "measure"


def test_the_pointer_shows_what_a_press_would_do(bench):
    b = bench(["example-blot.png"])
    b.click(b.point(1625, 637))   # selected
    r = b.boxes[0].rect
    cx, cy = (r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2

    def shape(pt):
        QTest.mouseMove(b.canvas, pt)
        settle()
        return b.canvas.cursor().shape()
    assert shape(b.point(cx, cy)) == Qt.CursorShape.OpenHandCursor
    assert shape(b.point(r.x1, cy)) == Qt.CursorShape.SizeHorCursor
    assert shape(b.point(cx, r.y1)) == Qt.CursorShape.SizeVerCursor
    assert shape(b.point(r.x0, r.y0)) == Qt.CursorShape.SizeFDiagCursor
    assert shape(b.point(r.x1, r.y0)) == Qt.CursorShape.SizeBDiagCursor
    assert shape(b.point(900, 100)) == Qt.CursorShape.CrossCursor
    assert shape(QPoint(5, 5)) == Qt.CursorShape.ArrowCursor
