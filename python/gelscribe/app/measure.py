"""The Measure tool's side of the workspace: boxes around bands, their numbers, and the table's CSV. The arithmetic is core/ops.py's
(the same as the Mac app's, number for number); this is the state and the undoable actions behind the canvas and the panel."""
from __future__ import annotations

import copy
import csv
import io
import math
import os
import re
from pathlib import Path
from typing import Optional

from ..core import ops
from ..core.model import BandBox, PixelRect, sround

#: the edges a handle moves: one letter each (l, r, t, b), two for a corner
LEFT, RIGHT, TOP, BOTTOM = "l", "r", "t", "b"

_LINE_BREAKS = re.compile("\r\n|[\t\n\r\x0b\x0c\x85  ]")


def tabbed(text: str) -> str:
    """CSV text with a tab between the cells instead of a comma. Read as CSV, so a quoted cell (a name with a comma) stays one
    cell; a tab or line break inside one becomes a space, so every row stays one line of the same number of cells."""
    out = []
    for row in csv.reader(io.StringIO(text, newline="")):
        out.append("\t".join(_LINE_BREAKS.sub(" ", cell) for cell in row) + "\n")
    return "".join(out)


def is_jpeg(data: bytes) -> bool:
    """A JPEG file, by its first bytes (the name may say anything)."""
    return data[:3] == b"\xff\xd8\xff"


def whole(v: float) -> str:
    """"12,345": a signal as a whole number."""
    if not math.isfinite(v) or abs(v) >= 9e15:
        return "–"
    return f"{int(sround(v)):,}"


class MeasureActions:
    """Mixed into Workspace. Boxes are in the pixels of their gel as shown; a box is picked by its place in the list
    (selection is ("box", i), and its number in the table is i + 1)."""

    def _init_measure(self) -> None:
        #: what the last click of the Measure tool has to say (no band there), shown in its panel
        self.measure_note: Optional[str] = None
        #: the box the others are shown against in the table: view state only, not in the project or the CSV
        self.measure_reference: Optional[int] = None
        self._measure_cache = None   # (key, rows) as last measured

    # ------------------------------------------------------------------------------------------------ numbers

    def _measure_working(self, strip: Optional[int]):
        return self.working if strip is None else self.strip_working(strip)

    def _measure_rows(self):
        """Every box measured, in list order, each with the box's own number: None for a box on a gel that can't be read. The sums
        are made again only when a box, the background settings or a gel's pixels change; the lane a box is in follows the
        dividers, which cost nothing to ask."""
        p = self.project
        boxes = p.measure.boxes
        workings = [self.working] + self.strip_workings
        key = (p.measure.background, p.measure.border,
               tuple((b.rect.x0, b.rect.y0, b.rect.x1, b.rect.y1, b.strip, b.name) for b in boxes),   # (the name is in the rows too)
               (p.display.bands_dark,) + tuple(s.display.bands_dark for s in p.strips))
        c = self._measure_cache
        if c is not None and c[0] == key and len(c[1]) == len(workings) and all(a is b for a, b in zip(c[1], workings)):
            rows = c[2]
        else:
            made = iter(ops.measure_all(p, self._measure_working))
            rows = []
            for b in boxes:
                ok = (b.strip is None or 1 <= b.strip <= len(p.strips)) and self._measure_working(b.strip) is not None
                rows.append(next(made) if ok else None)   # measure_all leaves out exactly the boxes this skips
            self._measure_cache = (key, workings, rows)
        out = []
        for b, row in zip(boxes, rows):
            size = self.gel_size(b.strip)
            if row is not None and size is not None:
                row.lane = ops.box_lane(p, b, size[0], size[1])
            out.append(row)
        return out

    @property
    def measured_boxes(self) -> list:
        """One entry for each box, in list order: its measurement, or None while its gel can't be read."""
        return self._measure_rows()

    @property
    def measurements(self) -> list:
        """Every box measured, in list order (a box on a gel that can't be read is left out)."""
        return [r for r in self._measure_rows() if r is not None]

    @property
    def measure_warnings(self) -> list[str]:
        """What to know about the pictures the numbers come from: said of the gels that have boxes (of the chosen gel before there
        are any), each only when it is true."""
        p = self.project
        gels: list[Optional[int]] = []
        for b in p.measure.boxes:
            if b.strip not in gels:
                gels.append(b.strip)
        if not gels:
            gels = [self.active_strip]
        gels = sorted((k for k in gels if k is None or 1 <= k <= len(p.strips)), key=p.position_of)

        def source(k):
            w = self._measure_working(k)
            return w.source if w is not None else None

        def said(text: str, which: list) -> Optional[str]:
            if not which:
                return None
            return text if not p.strips else ", ".join(self.gel_name(k) for k in which) + ": " + text
        rows = self.measurements

        def mostly_negative(k) -> bool:
            signals = [m.signal for m in rows if m.strip == k]
            return sum(1 for v in signals if v < 0) * 2 > len(signals)
        negative = [k for k in gels if mostly_negative(k)]
        eight = [k for k in gels if source(k) is not None and source(k).bits <= 8]
        jpeg = [k for k in gels if source(k) is not None and is_jpeg(source(k).data)]
        straightened = [k for k in gels if not p.is_strict(k) and abs(p.rotate_deg if k is None else p.strips[k - 1].rotate_deg) > 1e-9]
        return [t for t in (said('Most signals are negative. Check "Bands are dark on light" in the Figure tab.', negative),
                            said("8-bit image: only 256 levels, so faint bands are coarse.", eight),
                            said("JPEG compression changes pixel values. Measure the original TIFF or PNG if you have it.", jpeg),
                            said("This gel is straightened, so its pixels are resampled. Measure before straightening for exact values.",
                                 straightened)) if t] + ops.loading_notes(p, rows)

    def measurements_csv(self) -> str:
        """The table as CSV, one row per box under a header row, from the gels' pixels as they are now."""
        self.settle()   # an angle still being made in the background is made now: the file's numbers are exact
        return ops.measurements_csv(self.measurements, self.project)

    def measurements_tsv(self) -> str:
        """The same table with tabs between the cells, for pasting into a spreadsheet."""
        return tabbed(self.measurements_csv())

    def export_measurements_csv_to(self, path) -> None:
        path = Path(path)
        tmp = path.with_name(path.name + ".part")
        tmp.write_bytes(self.measurements_csv().encode("utf-8"))
        os.replace(tmp, path)

    @property
    def measurements_file_name(self) -> str:
        """"<project name> measurements.csv": the project file's name, or the title or image name before it is saved."""
        if self.folder is not None:
            base = self.folder.stem
        else:
            from .window import file_stem
            base = file_stem(self.project.title or Path(self.project.image).stem)
        return base + " measurements.csv"

    # ------------------------------------------------------------------------------------------------ selection

    def selected_box(self) -> Optional[int]:
        """The selected box's place in the list, if one is selected and the Measure tool shows it."""
        s = self.selection
        if self.tool == "measure" and s and s[0] == "box" and 0 <= s[1] < len(self.project.measure.boxes):
            return s[1]
        return None

    def select_box(self, i: int) -> None:
        """A click on a row of the table: the box is selected on the canvas, with the Measure tool, where it can be seen: a gel view of
        another gel moves to the box's gel."""
        if self.tool != "measure":
            self.set_tool("measure")
        boxes = self.project.measure.boxes
        if self.shows_gel and i < len(boxes) and boxes[i].strip != self.active_strip:
            self.show_gel(boxes[i].strip)
        self.selection = ("box", i)
        self.view_changed.emit()

    # ------------------------------------------------------------------------------------------------ adding

    def add_box_at_figure(self, x: float, y: float) -> None:
        """A click of the Measure tool at figure point (x, y): a box around the band there, on the gel under it."""
        stack = self.shown_stack
        piece = stack.piece_at_figure_x(x, y) if stack is not None else None
        if piece is not None:
            qx, qy = piece.to_piece(x, y)
            self.add_box_on_gel(piece.strip, qx, qy)

    def add_box_on_gel(self, strip: Optional[int], x: float, y: float) -> None:
        """A box around the band at (x, y) of gel strip, in that gel's own pixels: proposed, so marked as found, and selected.
        One undo step. Where there is no band nothing is added, and the note says so."""
        self.settle()   # an angle still being made: the box goes on the pixels the gel will have
        self.measure_note = None
        dark = self.dark if strip is None else self._strip(strip, "dark")
        if dark is None:
            self.measure_note = "That gel's picture isn't loaded."
            self.view_changed.emit()
            return
        made = []
        self.edit("Add Band Box", lambda p: made.append(ops.add_box_at_band(p, dark, x, y, strip)))
        if made and made[0] is not None:
            self.selection = ("box", len(self.project.measure.boxes) - 1)
        else:
            self.measure_note = "No band found there. Drag to draw a box."
        self.view_changed.emit()

    # ------------------------------------------------------------------------------------------------ gestures (live, then end_gesture)

    def draw_box(self, index: Optional[int], strip: Optional[int], a: tuple, b: tuple) -> Optional[int]:
        """Live, while a box is drawn by hand on gel strip from a to b (its own pixels). The first call makes the box and returns
        its place in the list for the calls that follow; end_gesture makes the drag one undo step. There is a box only while the drag
        covers some of the gel, not when it runs beside it."""
        size = self.gel_size(strip)
        if size is None:
            return index
        x0, y0 = math.floor(min(a[0], b[0])), math.floor(min(a[1], b[1]))
        raw = PixelRect(float(x0), float(y0), float(max(math.ceil(max(a[0], b[0])), x0 + 1)),
                        float(max(math.ceil(max(a[1], b[1])), y0 + 1)))
        r = ops.fitted(raw, size[0], size[1])
        if r is None:
            return index
        made = [index]
        covers = a[0] != b[0] and a[1] != b[1]

        def fn(p):
            boxes = p.measure.boxes
            there = index is not None and index < len(boxes)
            if not covers:
                if there:
                    del boxes[index]   # (the box being drawn is the last one)
            elif there:
                boxes[index].rect = r
            else:
                boxes.append(BandBox(r, strip))
                made[0] = len(boxes) - 1
        self.live(fn)
        return made[0]

    def move_box(self, index: int, start: BandBox, dx: float, dy: float) -> None:
        """Live, while a box is dragged: start (the box as picked up) moved by (dx, dy) of its gel's pixels, kept whole inside the
        gel. A box that moved is the user's own from then on."""
        size = self.gel_size(start.strip)
        if size is None:
            return
        r0 = start.pixels   # what is drawn and measured (a box on a rotated gel keeps fractions): a drag writes whole pixels
        mx = min(max(sround(dx), -r0.x0), size[0] - r0.x1)
        my = min(max(sround(dy), -r0.y0), size[1] - r0.y1)
        r = start.rect   # not moved: exactly as it was
        if sround(dx) != 0 or sround(dy) != 0:
            f = ops.fitted(PixelRect(r0.x0 + mx, r0.y0 + my, r0.x1 + mx, r0.y1 + my), size[0], size[1])
            if f is None:
                return
            r = f
        self.live(lambda p: self._place_box(p, index, start, r))

    def resize_box(self, index: int, start: BandBox, edges: str, dx: float, dy: float) -> None:
        """Live, while an edge or corner of start is dragged by (dx, dy): those edges move, the others stay."""
        size = self.gel_size(start.strip)
        if size is None:
            return
        r0 = start.pixels
        x0, y0, x1, y1 = r0.x0, r0.y0, r0.x1, r0.y1
        if LEFT in edges:
            x0 += sround(dx)
        if RIGHT in edges:
            x1 += sround(dx)
        if TOP in edges:
            y0 += sround(dy)
        if BOTTOM in edges:
            y1 += sround(dy)
        r = start.rect
        if PixelRect(x0, y0, x1, y1) != r0:
            # dragged past the opposite edge, the box turns inside out and carries on
            lo_x, lo_y = min(x0, x1), min(y0, y1)
            f = ops.fitted(PixelRect(lo_x, lo_y, max(max(x0, x1), lo_x + 1), max(max(y0, y1), lo_y + 1)), size[0], size[1])
            if f is None:
                return
            r = f
        self.live(lambda p: self._place_box(p, index, start, r))

    @staticmethod
    def _place_box(p, index: int, start: BandBox, rect: PixelRect) -> None:
        """start at rect: back where it was picked up it is still the proposal it was, anywhere else it is the user's own."""
        if index < len(p.measure.boxes):
            box = p.measure.boxes[index]
            box.rect = rect
            box.source = start.source if rect == start.rect else None

    def nudge_box(self, index: int, dx: float, dy: float) -> None:
        boxes = self.project.measure.boxes
        if index < len(boxes):
            self.move_box(index, copy.deepcopy(boxes[index]), dx, dy)
            self.end_gesture("Nudge Band Box")

    # ------------------------------------------------------------------------------------------------ edits

    def delete_box(self, i: int) -> None:
        self.edit("Delete Band Box", lambda p: p.measure.boxes.pop(i) if i < len(p.measure.boxes) else None)
        sel = self.selection
        if sel and sel[0] == "box":   # the boxes after it moved up one
            self.selection = None if sel[1] == i else (("box", sel[1] - 1) if sel[1] > i else sel)
        ref = self.measure_reference
        if ref is not None:
            self.measure_reference = None if ref == i else (ref - 1 if ref > i else ref)
        self.view_changed.emit()

    def set_box_name(self, i: int, name: str) -> None:
        def fn(p):
            if i < len(p.measure.boxes):
                p.measure.boxes[i].name = name if name else None
        self.edit("Name Band Box", fn)

    def set_loading_control(self, i: Optional[int]) -> None:
        """The loading control: box i and the boxes that go with it (its name's, or its row's: ops.loading_row), instead of any before;
        None takes it away. One undo step."""
        which = ops.loading_row(self.measurements, i) if i is not None else set()

        def fn(p):
            for j, b in enumerate(p.measure.boxes):
                b.is_loading = j in which
        self.edit("Remove Loading Control" if i is None else "Set Loading Control", fn)

    def set_loading(self, i: int, on: bool) -> None:
        """One box in or out of the loading control, where the row was taken wrongly."""
        def fn(p):
            if i < len(p.measure.boxes):
                p.measure.boxes[i].is_loading = on
        self.edit("Add to Loading Control" if on else "Take Out of Loading Control", fn)

    def confirm_boxes(self, only: Optional[int] = None) -> None:
        """Every proposed box (dashed) becomes the user's own; only confirms just that one."""
        def fn(p):
            for i, b in enumerate(p.measure.boxes):
                if only is None or i == only:
                    b.source = None
        self.edit("Confirm Band Boxes" if only is None else "Confirm Band Box", fn)

    def clear_boxes(self) -> None:
        self.edit("Clear Band Boxes", lambda p: p.measure.boxes.clear())
        if self.selection and self.selection[0] == "box":
            self.selection = None
        self.measure_reference = None
        self.measure_note = None
        self.view_changed.emit()

    def set_box_background(self, background: str) -> None:
        def fn(p):
            p.measure.background = background
        self.edit("Band Background", fn)

    def set_box_border(self, width: int) -> None:
        def fn(p):
            p.measure.border = min(20, max(1, int(width)))
        self.edit("Background Border", fn)
