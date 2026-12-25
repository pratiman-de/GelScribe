"""The Measure tool on the canvas: hit testing, the drags that draw, move and resize a box, the cursors, and the boxes themselves.
Mixed into Canvas. Boxes are drawn only while the tool is on (and guides are shown): never part of the figure or an export."""
from __future__ import annotations

import copy
import math
from dataclasses import dataclass
from typing import Callable, Optional

from PySide6.QtCore import QPointF, QRectF, Qt
from PySide6.QtGui import QColor, QPen

from ..core.model import BandBox, PixelRect
from . import theme
from .measure import BOTTOM, LEFT, RIGHT, TOP

BOX = QColor(115, 242, 153)


@dataclass
class GelOnCanvas:
    """A gel as it is on the canvas: its number and size, the part of it on view (its own pixels), and the way from its own
    pixels to view points and back."""
    strip: Optional[int]
    width: int
    height: int
    shown: PixelRect
    to_view: Callable[[float, float], QPointF]
    to_gel: Callable[[QPointF], tuple]

    def rect(self, r: PixelRect) -> QRectF:
        a, b = self.to_view(r.x0, r.y0), self.to_view(r.x1, r.y1)
        return QRectF(QPointF(min(a.x(), b.x()), min(a.y(), b.y())), QPointF(max(a.x(), b.x()), max(a.y(), b.y())))

    @property
    def frame(self) -> QRectF:
        """Where the part on view is, in view points."""
        return self.rect(self.shown)

    def pixel(self, p: QPointF) -> tuple[float, float]:
        """A view point as this gel's pixel, kept inside the part on view."""
        x, y = self.to_gel(p)
        s = self.shown
        return min(max(x, s.x0), s.x1), min(max(y, s.y0), s.y1)


@dataclass
class ShownBox:
    index: int
    box: BandBox
    gel: GelOnCanvas
    rect: QRectF


class MeasureCanvas:
    def gels_on_canvas(self) -> list[GelOnCanvas]:
        """The gels on the canvas, each where it sits in the figure (one gel on view by itself is a figure too)."""
        ws = self.ws
        stack = ws.shown_stack
        if self.full_view or ws.shown_layout is None or stack is None:
            return []
        return [GelOnCanvas(q.strip, q.width, q.height, PixelRect(q.source_left, q.source_top, q.source_right, q.source_bottom),
                            lambda x, y, q=q: self.px_view(*q.to_figure(x, y)),
                            lambda pt, q=q: q.to_piece(*self.view_px(pt)))
                for q in stack.pieces]

    def _shown_boxes(self, gels: list[GelOnCanvas]) -> list[ShownBox]:
        """The boxes that are on view, numbered as the table numbers them (from 1: index + 1), with where each is drawn."""
        out = []
        for i, box in enumerate(self.ws.project.measure.boxes):
            gel = next((g for g in gels if g.strip == box.strip), None)
            if gel is None:
                continue
            r, s = box.pixels, gel.shown   # what is measured, to the pixel
            if not (r.x1 > s.x0 and r.x0 < s.x1 and r.y1 > s.y0 and r.y0 < s.y1):   # cropped out of the figure
                continue
            out.append(ShownBox(i, box, gel, gel.rect(r)))
        return out

    @staticmethod
    def _box_handle(p: QPointF, r: QRectF) -> Optional[str]:
        """The edges a press at p would drag on a selected box drawn at r: within a few points of an edge, outside it or just
        inside (less far inside a small box, so its middle is left for moving it)."""
        t = 6.0
        in_x, in_y = min(t, r.width() / 3), min(t, r.height() / 3)
        if not (r.left() - t <= p.x() <= r.right() + t and r.top() - t <= p.y() <= r.bottom() + t):
            return None
        e = ""
        if p.x() <= r.left() + in_x:
            e += LEFT
        elif p.x() >= r.right() - in_x:
            e += RIGHT
        if p.y() <= r.top() + in_y:
            e += TOP
        elif p.y() >= r.bottom() - in_y:
            e += BOTTOM
        return e or None

    def _selected_handle(self, p: QPointF, shown: list[ShownBox], gels: list[GelOnCanvas]) -> tuple:
        """The selected box and the edges of it a press at p would drag, (None, None) for none. Not over another gel: a box can reach
        past what the figure shows of its own gel, and the press is for the gel that is there."""
        sel = self.ws.selected_box()
        s = next((s for s in shown if s.index == sel), None) if sel is not None else None
        edges = self._box_handle(p, s.rect) if s is not None else None
        if not edges or any(g.strip != s.gel.strip and g.frame.contains(p) for g in gels):
            return None, None
        return s, edges

    def _box_at(self, p: QPointF, shown: list[ShownBox]) -> Optional[ShownBox]:
        """The box under p: the selected one if it is there, else the smallest (so a box inside another can be reached)."""
        under = [s for s in shown if s.rect.adjusted(-3, -3, 3, 3).contains(p) and s.gel.frame.adjusted(-3, -3, 3, 3).contains(p)]
        sel = self.ws.selected_box()
        return next((s for s in under if s.index == sel), None) or min(under, key=lambda s: s.rect.width() * s.rect.height(), default=None)

    # ------------------------------------------------------------------------------------------------ mouse

    def _press_box(self, pt: QPointF, alt: bool) -> None:
        """A press of the Measure tool at pt: a handle of the selected box resizes it, a box is selected and moves, empty gel starts
        a box (a click proposes one around the band there, a drag draws one); Alt deletes the box under it. The gel under the
        press becomes the chosen gel."""
        ws = self.ws
        gels = self.gels_on_canvas()
        shown = self._shown_boxes(gels)

        def choose(gel: GelOnCanvas) -> None:
            if ws.project.strips and not ws.shows_gel and gel.strip != ws.active_strip:
                ws.choose_gel(gel.strip)
        s, edges = self._selected_handle(pt, shown, gels)
        if s is not None:
            if alt:
                ws.delete_box(s.index)
            else:
                self.drag = ("box", ("resize", s.index, copy.deepcopy(s.box), edges, s.gel.to_gel(pt)))
            return
        s = self._box_at(pt, shown)
        if s is not None:
            if alt:
                ws.delete_box(s.index)
                return
            choose(s.gel)
            ws.selection = ("box", s.index)
            ws.view_changed.emit()
            self.setCursor(Qt.CursorShape.ClosedHandCursor)
            self.drag = ("box", ("move", s.index, copy.deepcopy(s.box), s.gel.to_gel(pt)))
            return
        ws.selection = None
        gel = next((g for g in gels if g.frame.adjusted(-2, -2, 2, 2).contains(pt)), None)
        if gel is not None:
            choose(gel)
            self.drag = ("box", ("new", gel.strip, gel.pixel(pt), pt, None))
        ws.view_changed.emit()

    def _box_dragged(self, drag: tuple, pt: QPointF) -> tuple:
        """The pointer moved to pt during drag: the box follows, live. Returns the drag that carries on."""
        ws = self.ws
        gels = self.gels_on_canvas()
        kind = drag[0]
        if kind == "new":
            _, strip, start, at, index = drag
            gel = next((g for g in gels if g.strip == strip), None)
            if gel is None or (index is None and math.hypot(pt.x() - at.x(), pt.y() - at.y()) <= 3):   # still a click
                return drag
            made = ws.draw_box(index, strip, start, gel.pixel(pt))
            ws.selection = ("box", made) if made is not None and made < len(ws.project.measure.boxes) else None
            return ("new", strip, start, at, made)
        gel = next((g for g in gels if g.strip == drag[2].strip), None)
        if gel is None:
            return drag
        qx, qy = gel.to_gel(pt)
        if kind == "move":
            _, index, start, frm = drag
            ws.move_box(index, start, qx - frm[0], qy - frm[1])
        else:
            _, index, start, edges, frm = drag
            ws.resize_box(index, start, edges, qx - frm[0], qy - frm[1])
        return drag

    def _box_released(self, drag: tuple) -> None:
        """The button came up: a drag is one undo step; a press that never moved is a click on a band."""
        ws = self.ws
        if drag[0] == "new":
            _, strip, start, _at, index = drag
            if index is None:
                ws.add_box_on_gel(strip, start[0], start[1])
            else:
                ws.end_gesture("Draw Band Box")
        elif drag[0] == "move":
            ws.end_gesture("Move Band Box")
        else:
            ws.end_gesture("Resize Band Box")

    def _box_cursor(self, pt: Optional[QPointF]) -> Qt.CursorShape:
        """The Measure tool's pointer: resize arrows over the selected box's handles, a hand over a box, a cross over empty gel."""
        if pt is None:
            return Qt.CursorShape.ArrowCursor
        gels = self.gels_on_canvas()
        shown = self._shown_boxes(gels)
        e = self._selected_handle(pt, shown, gels)[1]
        if e:
            if len(e) == 2:
                return Qt.CursorShape.SizeFDiagCursor if e in (LEFT + TOP, RIGHT + BOTTOM) else Qt.CursorShape.SizeBDiagCursor
            return Qt.CursorShape.SizeHorCursor if e in (LEFT, RIGHT) else Qt.CursorShape.SizeVerCursor
        if self._box_at(pt, shown) is not None:
            return Qt.CursorShape.OpenHandCursor
        return Qt.CursorShape.CrossCursor if any(g.frame.contains(pt) for g in gels) else Qt.CursorShape.ArrowCursor

    # ------------------------------------------------------------------------------------------------ drawing

    def _draw_boxes(self, p) -> None:
        """The boxes, each with its number: a proposal dashed (every guess is marked), one placed or adjusted by hand solid, the
        selected one in the accent colour with its handles."""
        ws = self.ws
        sel = ws.selected_box()
        for s in self._shown_boxes(self.gels_on_canvas()):
            selected, guess = s.index == sel, s.box.source is not None
            color = QColor(theme.ACCENT) if selected else BOX
            r = s.rect
            p.save()
            p.setClipRect(s.gel.frame.adjusted(-2, -2, 2, 2))   # a box that reaches past what the figure shows of its gel stops there
            p.setBrush(Qt.BrushStyle.NoBrush)
            p.setPen(QPen(QColor(0, 0, 0, 89), 4 if selected else 3))
            p.drawRect(r)
            width = 2.0 if selected else 1.25
            pen = QPen(color, width)
            if guess:
                pen.setDashPattern([5 / width, 4 / width])
            p.setPen(pen)
            p.drawRect(r)
            p.restore()
            if selected:
                for x in (r.left(), r.center().x(), r.right()):
                    for y in (r.top(), r.center().y(), r.bottom()):
                        if not (x == r.center().x() and y == r.center().y()):
                            self._handle(p, QPointF(x, y), color)
            at = QPointF(r.left() + 6, r.top() - 13)
            if guess:
                self._badge(p, str(s.index + 1), at, QColor(0, 0, 0, 0), color, outline=color)
            else:
                shade = QColor(color)
                shade.setAlphaF(0.9)
                self._badge(p, str(s.index + 1), at, shade, QColor(255, 255, 255) if selected else QColor(0, 0, 0))
