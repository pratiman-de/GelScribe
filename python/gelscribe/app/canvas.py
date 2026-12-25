"""The canvas: the figure exactly as it exports, with the guides for placing lanes, ticks and names on top. Crop and
Straighten show the whole image instead. One gel on view by itself (the switcher's Gel N) is a small figure of its own."""
from __future__ import annotations

import math
import sys
from typing import Optional

from PySide6.QtCore import QEvent, QPoint, QPointF, QRectF, Qt, Signal
from PySide6.QtGui import (QColor, QFont, QFontMetricsF, QImage, QKeyEvent, QMouseEvent, QPainter, QPainterPath, QPen,
                           QPolygonF, QWheelEvent)
from PySide6.QtWidgets import QApplication, QWidget

from ..core import ops
from ..core import render
from ..core.layout import FigureLayout
from ..core.model import PixelRect, Role, format_size, sround
from . import theme
from .measure_canvas import MeasureCanvas
from .workspace import FULL_IMAGE_TOOLS, Workspace

LANE = QColor(89, 204, 255)
TICK = QColor(255, 209, 26)
NAME = QColor(255, 102, 140)
GRAY = QColor(142, 142, 147)
ACCENT = QColor(61, 123, 246)


class Canvas(MeasureCanvas, QWidget):
    tick_editor = Signal(int, QPoint)        # band index, where (global)
    name_editor = Signal(int, QPoint)
    text_editor = Signal(object, QPoint)     # Role
    lane_editor = Signal(int, QPoint)        # the label of a lane that has none yet
    group_editor = Signal(int, int)          # a new group over these lanes (first, last)
    zoom_changed = Signal(int)

    def __init__(self, ws: Workspace):
        super().__init__()
        self.ws = ws
        self.zoom: Optional[float] = None   # None = fit
        self.pan = QPointF(0, 0)
        self.drag = None
        self.press = None
        self.group_lanes: Optional[tuple] = None   # the lanes the group label being typed will stand over, marked until it is there
        self.gel_press: Optional[QPointF] = None   # where a gel was pressed, until it has moved far enough to be a drag
        self.view_before = (None, QPointF(0, 0))   # the zoom and pan when the mouse went down, for cancel_drag
        self.hover: Optional[QPointF] = None
        self.space_down = False
        self.setMouseTracking(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setMinimumSize(400, 300)
        if sys.platform != "darwin":   # touchscreens; a Mac trackpad pinch arrives as a native gesture (see event)
            self.grabGesture(Qt.GestureType.PinchGesture)
        ws.changed.connect(self.update)
        ws.view_changed.connect(self._view_changed)
        ws.zoom_request.connect(self.handle_zoom)

    def _view_changed(self):
        self.update()
        self.update_cursor()

    # ------------------------------------------------------------------------------------------------ mapping

    @property
    def full_view(self) -> bool:
        """Whether the canvas shows the chosen gel whole, in its own pixels: to crop or straighten it."""
        return self.ws.tool in FULL_IMAGE_TOOLS

    def available(self) -> QRectF:
        return QRectF(self.rect()).adjusted(28, 28, -28, -28)

    def content_size(self) -> tuple[float, float]:
        if self.full_view:   # the chosen gel's whole image
            w, h = self.ws.active_size
            return max(1, w), max(1, h)
        l = self.ws.shown_layout
        return (l.size[0], l.size[1]) if l else (1, 1)

    def fit_scale(self) -> float:
        sw, sh = self.content_size()
        a = self.available()
        return max(1e-4, min(a.width() / sw, a.height() / sh))

    def scale(self) -> float:
        return self.zoom if self.zoom is not None else self.fit_scale()

    def clamped(self, p: QPointF, sc: float) -> QPointF:
        """Pan stays on screen: a smaller figure up to the view's edges, a larger one until its edge is 20 px in."""
        sw, sh = self.content_size()
        a = self.available()
        lx = abs(a.width() - sw * sc) / 2 + 20
        ly = abs(a.height() - sh * sc) / 2 + 20
        return QPointF(min(lx, max(-lx, p.x())), min(ly, max(-ly, p.y())))

    def origin(self) -> QPointF:
        sw, sh = self.content_size()
        a = self.available()
        sc = self.scale()
        pn = self.clamped(self.pan, sc)
        return QPointF(round(a.center().x() - sw * sc / 2 + pn.x()), round(a.center().y() - sh * sc / 2 + pn.y()))

    def to_view(self, x: float, y: float) -> QPointF:
        o, sc = self.origin(), self.scale()
        return QPointF(o.x() + x * sc, o.y() + y * sc)

    def to_model(self, p: QPointF) -> tuple[float, float]:
        o, sc = self.origin(), self.scale()
        return (p.x() - o.x()) / sc, (p.y() - o.y()) / sc

    def px_view(self, x: float, y: float) -> QPointF:
        """Gel pixel → view point (figure mode)."""
        return self.to_view(*self.ws.shown_layout.point(x, y))

    def view_px(self, p: QPointF) -> tuple[float, float]:
        return self.ws.shown_layout.pixel(*self.to_model(p))

    def rect_view(self, x, y, w, h) -> QRectF:
        a, b = self.to_view(x, y), self.to_view(x + w, y + h)
        return QRectF(a, b)

    def gel_view(self) -> QRectF:
        g = self.ws.shown_layout.gel_rect
        return self.rect_view(g.x, g.y, g.w, g.h)

    def zoom_percent(self) -> int:
        return int(round(self.scale() * 100))

    def reveal(self, r: QRectF):
        """Moves the view just enough to have r (view points) in it. What can be seen already stays where it is."""
        a, sight = self.available(), QRectF(self.rect())

        def by(r0, r1, s0, s1, a0, a1):
            return a0 - r0 if r0 < s0 else a1 - r1 if r1 > s1 else 0.0
        dx = by(r.left(), r.right(), sight.left(), sight.right(), a.left(), a.right())
        dy = by(r.top(), r.bottom(), sight.top(), sight.bottom(), a.top(), a.bottom())
        if dx or dy:
            now = self.clamped(self.pan, self.scale())
            self.pan = self.clamped(QPointF(now.x() + dx, now.y() + dy), self.scale())
            self.update()

    def fit(self):
        self.zoom = None
        self.pan = QPointF(0, 0)
        self.update()
        self.zoom_changed.emit(self.zoom_percent())

    def handle_zoom(self, z: str):
        dpr = self.devicePixelRatioF() or 1
        if z == "fit":
            self.fit()
            return
        if z == "actual":
            self.zoom = (1 / (self.ws.shown_layout.pt_per_px * dpr)) if (self.ws.shown_layout and not self.full_view) else 1 / dpr
        elif z in ("in", "out"):
            self.zoom_by(1.25 if z == "in" else 0.8, self.available().center())
            return
        self.update()
        self.zoom_changed.emit(self.zoom_percent())

    def zoom_by(self, f: float, around: QPointF):
        mx, my = self.to_model(around)
        ns = min(60.0, max(0.02, self.scale() * f))
        sw, sh = self.content_size()
        a = self.available()
        cx, cy = a.center().x() - sw * ns / 2, a.center().y() - sh * ns / 2
        self.pan = self.clamped(QPointF(around.x() - mx * ns - cx, around.y() - my * ns - cy), ns)
        self.zoom = ns
        self.update()
        self.zoom_changed.emit(self.zoom_percent())

    # ------------------------------------------------------------------------------------------------ drawing

    def paintEvent(self, _e):
        p = QPainter(self)
        p.fillRect(self.rect(), theme.qcolor("canvas"))
        ws = self.ws
        if ws.working is None or ws.shown_layout is None:
            return
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        if self.full_view:
            self._draw_full(p)
            if ws.tool == "straighten":
                self._draw_straighten(p)
            else:
                self._draw_crop(p)
            return
        l = ws.shown_layout
        page = self.rect_view(0, 0, l.size[0], l.size[1])
        p.fillRect(page.translated(0, 6).adjusted(-2, 0, 2, 4), QColor(0, 0, 0, theme.C["page_shadow"]))
        p.fillRect(page, QColor(255, 255, 255))
        p.save()
        p.setClipRect(page)
        o, sc = self.origin(), self.scale()
        p.translate(o)
        p.scale(sc, sc)
        p.setRenderHint(QPainter.RenderHint.TextAntialiasing, True)
        smooth = sc * l.pt_per_px * (self.devicePixelRatioF() or 1) < 1
        self._draw_gel(p, l, smooth)
        render.draw_overlay(p, l)
        p.restore()
        if ws.show_guides:
            self._draw_guides(p, l)
            if ws.tool == "measure":
                self._draw_boxes(p)
        self._draw_group(p)

    def _draw_gel(self, p: QPainter, l: FigureLayout, smooth: bool):
        """The gel of the figure, painted from each gel's own cached picture, placed as the stack places it (cut to its
        rows and columns, shifted and stretched to line up), with black or white lines between neighbours. Nothing is composed
        into one picture, so dragging a gel costs only a repaint."""
        g = l.gel_rect
        area = QRectF(g.x, g.y, g.w, g.h)
        layers = self.ws.gel_layers()
        crop, k = l.crop, l.pt_per_px
        p.save()
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, smooth)
        p.fillRect(area, QColor(255, 255, 255))
        line = QColor(*self.ws.line_rgb)
        for n, (q, img) in enumerate(layers):
            if n > 0:
                above = layers[n - 1][0]
                if q.side_by_side:   # a vertical line the figure's whole height, between the columns
                    p.fillRect(QRectF(g.x + (above.right - crop.x0) * k, g.y, (q.left - above.right) * k, g.h), line)
                else:
                    p.fillRect(QRectF(g.x, g.y + (above.bottom - crop.y0) * k, g.w, (q.top - above.bottom) * k), line)
            if img is None:
                continue
            # its picture's kept columns and rows, and where they go (cut at the picture's edges); the figure stays blank white
            # where the gel has no columns
            x0, x1 = q.source_left, q.source_right
            y0, y1 = q.source_top, q.source_bottom
            to = QRectF(g.x + (q.left - crop.x0) * k, g.y + (q.top - crop.y0) * k, (q.right - q.left) * k, (q.bottom - q.top) * k)
            cx0, cx1, cy0, cy1 = max(x0, 0.0), min(x1, float(img.width())), max(y0, 0.0), min(y1, float(img.height()))
            if cx1 <= cx0 or cy1 <= cy0 or x1 <= x0 or y1 <= y0:
                continue
            sx, sy = to.width() / (x1 - x0), to.height() / (y1 - y0)
            turn = self.ws.pending_rotation(q.strip)
            small = self.ws.preview_image(q.strip) if turn else None
            if small is not None:   # its angle is being changed: the last exact picture, turned by the difference
                p.save()
                p.setClipRect(to)
                p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
                p.translate(to.x() - x0 * sx, to.y() - y0 * sy)
                p.scale(sx, sy)
                self._draw_turned(p, small, img.width(), img.height(), turn, self.ws.figure_fill(q.strip))
                p.restore()
                continue
            p.drawImage(QRectF(to.x() + (cx0 - x0) * sx, to.y() + (cy0 - y0) * sy, (cx1 - cx0) * sx, (cy1 - cy0) * sy),
                        img, QRectF(cx0, cy0, cx1 - cx0, cy1 - cy0))
        p.restore()

    @staticmethod
    def _draw_turned(p: QPainter, small: QImage, w: float, h: float, degrees: float, fill: float):
        """The picture (small, a reduced copy of the one w x h pixels in the painter's units) turned counter-clockwise by degrees
        about its centre, with the corners it uncovers in the fill gray. A transform of the painter: nothing is resampled at
        full size."""
        gray = int(round(min(max(fill, 0.0), 1.0) * 255))
        p.fillRect(QRectF(0, 0, w, h), QColor(gray, gray, gray))
        p.translate(w / 2, h / 2)
        p.rotate(-degrees)   # Qt turns clockwise for a positive angle (y runs down)
        p.translate(-w / 2, -h / 2)
        p.drawImage(QRectF(0, 0, w, h), small)

    def _draw_full(self, p: QPainter):
        ws = self.ws
        w, h = ws.active_size
        r = self.rect_view(0, 0, w, h)
        p.fillRect(r, QColor(255, 255, 255))
        img = ws.active_view
        if img is None:
            return
        p.save()
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, self.scale() * (self.devicePixelRatioF() or 1) < 1)
        turn = ws.pending_rotation(ws.active_strip)
        small = ws.preview_image(ws.active_strip) if turn else None
        if small is not None:   # its angle is being changed: the last exact picture, turned by the difference
            p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
            p.setClipRect(r)
            p.translate(r.x(), r.y())
            p.scale(r.width() / max(w, 1), r.height() / max(h, 1))
            self._draw_turned(p, small, w, h, turn, ws.figure_fill(ws.active_strip))
        else:
            p.drawImage(r, img)
        p.restore()

    def _lane_lines(self, p: QPainter):
        """The dividers faintly over the whole gel, to crop around the lanes: a stacked gel's straight down where its lanes were
        lined up, side by side each gel's own."""
        ws = self.ws
        k = ws.active_strip
        h = ws.active_size[1]
        q = ws.shown_stack.piece(k) if (k is not None and ws.shown_stack) else None
        for d in ws.project.lanes_of(k).dividers if ws.project.is_side_by_side else ws.project.lanes.dividers:
            a, b = d.x_top, d.x_bottom
            if q is not None and not ws.project.is_side_by_side:
                a = b = q.scale * d.x_at(ws.crop.y0, float(ws.image_h)) + q.shift
            self._line(p, self.to_view(a, 0), self.to_view(b, h), QColor(89, 204, 255, 115), 1)

    def _draw_crop(self, p: QPainter):
        ws = self.ws
        w, h = ws.active_size
        full = self.rect_view(0, 0, w, h)
        k = ws.active_strip
        c = ws.active_strip_rect or ws.crop
        cr = self.rect_view(c.x0, c.y0, c.width, c.height)
        path = QPainterPath()
        path.setFillRule(Qt.FillRule.OddEvenFill)
        path.addRect(full)
        path.addRect(cr)
        p.fillPath(path, QColor(0, 0, 0, 140))
        self._lane_lines(p)
        p.setPen(QPen(QColor(255, 255, 255), 1.5))
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawRect(cr)
        pen = QPen(QColor(255, 255, 255), 4)
        pen.setCapStyle(Qt.PenCapStyle.FlatCap)
        p.setPen(pen)
        L = 16
        for (pt, dx, dy) in [(cr.topLeft(), 1, 1), (cr.topRight(), -1, 1), (cr.bottomLeft(), 1, -1),
                             (cr.bottomRight(), -1, -1)]:
            p.drawPolyline(QPolygonF([QPointF(pt.x() + dx * L, pt.y()), pt, QPointF(pt.x(), pt.y() + dy * L)]))
        for mid in [QPointF(cr.center().x(), cr.top()), QPointF(cr.center().x(), cr.bottom()),
                    QPointF(cr.left(), cr.center().y()), QPointF(cr.right(), cr.center().y())]:
            self._handle(p, mid, QColor(255, 255, 255))
        gel = f"{ws.gel_name(k)} · " if k is not None else ""
        self._badge(p, f"{gel}{int(c.width)} × {int(c.height)} px", QPointF(cr.center().x(), cr.bottom() + 18),
                    QColor(46, 46, 50, 240), QColor(255, 255, 255))

    def _draw_side_dividers(self, p: QPainter, l: FigureLayout, stack, gel: QRectF):
        """Side by side: every gel's own dividers where that gel sits in the figure, and the lane numbers the labels use
        (numbered from the left across all the gels)."""
        ws = self.ws
        pr = ws.project
        editing = ws.tool == "lanes"
        for q in stack.pieces:
            lanes = pr.lanes_of(q.strip)
            h = float(q.height)
            kept = PixelRect(q.source_left, q.source_top, q.source_right, q.source_bottom)
            for i, d in enumerate(lanes.dividers):
                if not self.shows_divider(d, kept, h):
                    continue
                top = self.px_view(*q.to_figure(d.x_at(q.source_top, h), q.source_top))
                bot = self.px_view(*q.to_figure(d.x_at(q.source_bottom, h), q.source_bottom))
                s = q.strip == ws.lane_gel and ws.selection == ("divider", i)
                c = QColor(LANE)
                c.setAlphaF(0.95 if editing or s else 0.6)
                self._line(p, top, bot, QColor(0, 0, 0, 90 if editing else 38), 4 if s else 3)
                self._line(p, top, bot, c, 2 if s else 1.25)
                if editing or s:   # as on a single gel: the dot to move it, the ends to tilt it
                    dy = min(max(d.dot_y, q.source_top), q.source_bottom)
                    self._circle(p, self.px_view(*q.to_figure(d.x_at(dy, h), dy)), 6 if s else 5, c, QColor(255, 255, 255), 1.5)
                    self._handle(p, top, c)
                    self._handle(p, bot, c)
            first = pr.lane_numbers(q.strip).start
            for i, c in enumerate(lanes.centers):
                if q.source_left <= c <= q.source_right:
                    at = self.px_view(q.to_figure(c, 0)[0], q.top)
                    col = QColor(LANE)
                    col.setAlphaF(0.85)
                    self._badge(p, str(first + i), QPointF(at.x(), gel.top() + 14), col, QColor(0, 0, 0))

    def side_tick_columns(self, strip: Optional[int], fy: float) -> Optional[tuple[float, float]]:
        """Side by side: the columns a tick of gel strip is drawn across, in view points (its ladder lane in the figure)."""
        ws = self.ws
        q = ws.shown_stack.piece(strip) if ws.shown_stack else None
        if q is None:
            return None
        a, z = q.left, q.left + (q.right - q.left) * 0.12
        ll = ws.project.ladder_lane_x(strip, ws.project.ladder.lane if ws.project.ladder else 1)
        if ll is not None:
            half = ll[1] / 0.85 / 2
            a, z = q.to_figure(ll[0] - half, 0)[0], q.to_figure(ll[0] + half, 0)[0]
        return self.px_view(a, fy).x(), self.px_view(z, fy).x()

    @staticmethod
    def shows_divider(d, kept: PixelRect, height: float) -> bool:
        """Whether any of divider d lies in the part of its gel the figure keeps. One cropped away would stand in the blank margin."""
        a, b = d.x_at(kept.y0, height), d.x_at(kept.y1, height)
        return max(a, b) >= kept.x0 and min(a, b) <= kept.x1

    def _draw_straighten(self, p: QPainter):
        ws = self.ws
        r = self.rect_view(0, 0, *ws.active_size)
        p.save()
        p.setClipRect(r)
        grid = QColor(77, 204, 255, 82)
        step = r.height() / 12
        for k in range(1, 12):
            y = r.top() + step * k
            self._line(p, QPointF(r.left(), y), QPointF(r.right(), y), grid, 1)
        x = r.left() + step
        while x < r.right() - 1:
            self._line(p, QPointF(x, r.top()), QPointF(x, r.bottom()), grid, 1)
            x += step
        p.restore()
        if self.drag and self.drag[0] == "level":
            a, b = self.drag[1], self.drag[2]
            va, vb = self.to_view(*a), self.to_view(*b)
            self._line(p, va, vb, QColor(0, 0, 0, 128), 4)
            self._line(p, va, vb, LANE, 2)
            for v in (va, vb):
                self._circle(p, v, 4, LANE, QColor(255, 255, 255), 1.5)
            d = ops.leveling_angle(a, b)
            self._badge(p, f"{d:+.2f}°", QPointF((va.x() + vb.x()) / 2, (va.y() + vb.y()) / 2 - 18),
                        QColor(38, 38, 40, 240), QColor(255, 255, 255))
        else:
            a = 0 if ws.active_strict else ws.active_rotation
            gel = f"{ws.active_name} · " if ws.project.strips else ""
            self._badge(p, gel + f"Rotation {a:.2f}°" + (" · keeps original pixels" if ws.active_strict else ""),
                        QPointF(r.center().x(), r.bottom() + 18), QColor(46, 46, 50, 240), QColor(255, 255, 255))

    def _draw_guides(self, p: QPainter, l: FigureLayout):
        ws = self.ws
        pr = ws.project
        crop = ws.crop
        H = float(ws.image_h)
        gel = self.gel_view()
        tool = ws.tool
        sel = ws.selection
        stack = ws.shown_stack
        # with several gels, the one the inspector and crop/straighten act on
        if stack is not None and stack.has_strips:
            q = stack.piece(ws.active_strip)
            if q is not None:
                p.setPen(QPen(ACCENT, 2))   # what it keeps of the figure
                p.setBrush(Qt.BrushStyle.NoBrush)
                p.drawRoundedRect(QRectF(self.px_view(q.left, q.top), self.px_view(q.right, q.bottom)).adjusted(-3, -3, 3, 3), 3, 3)
        # lane dividers: in the gel with the lanes as placed; through the other gels straight down from the top of
        # the crop, where their lanes were lined up
        if stack is not None and stack.side_by_side:
            self._draw_side_dividers(p, l, stack, gel)
        # a stacked gel on its own: only its dashed lines (the dividers are set on the gel with the lanes)
        lanes_gel = stack is None or stack.piece(None) is not None
        for i, d in enumerate([] if (stack is not None and stack.side_by_side) else pr.lanes.dividers):
            if not self.shows_divider(d, crop, H):
                continue
            top = self.px_view(d.x_at(crop.y0, H), crop.y0)
            bot = self.px_view(d.x_at(crop.y1, H), crop.y1)
            s = sel == ("divider", i)
            faded = not (tool in ("lanes", "select") or s)
            c = QColor(LANE)
            c.setAlphaF(0.35 if faded else 0.95)
            if lanes_gel:
                self._line(p, top, bot, QColor(0, 0, 0, 38 if faded else 90), 4 if s else 3)
                self._line(p, top, bot, c, 2 if s else 1.25)
            for q in (stack.pieces if stack is not None else []):
                if q.strip is None:
                    continue
                x = d.x_at(crop.y0, H)
                a, b = self.px_view(x, q.top), self.px_view(x, q.bottom)
                self._line(p, a, b, QColor(0, 0, 0, 30 if faded else 76), 3)
                c2 = QColor(LANE)
                c2.setAlphaF(0.3 if faded else 0.75)
                self._line(p, a, b, c2, 1, dash=True)
            if not lanes_gel:
                continue
            dy = min(max(d.dot_y, crop.y0), crop.y1)
            self._circle(p, self.px_view(d.x_at(dy, H), dy), 6 if s else 5, c, QColor(255, 255, 255, 100 if faded else 255), 1.5)
            if not faded:
                self._handle(p, top, c)
                self._handle(p, bot, c)
        g = ws.geometry
        if tool == "lanes" and g and g.count > 0 and not (stack is not None and stack.side_by_side):
            first = pr.lane_numbers(None).start   # the gel with the lanes on its own, side by side: numbered across all the gels
            for n in range(1, g.count + 1):
                if not crop.x0 <= g.center(n, crop.y0) <= crop.x1:
                    continue
                c = self.px_view(g.center(n, crop.y0), crop.y0)
                self._badge(p, str(first + n - 1), QPointF(c.x(), gel.top() + 14), LANE, QColor(0, 0, 0))
        # ladder ticks
        lad = pr.ladder
        if lad and tool in ("ladder", "select"):
            for i, b in enumerate(lad.bands):
                fy = stack.figure_y(b.strip, b.y) if stack is not None else (b.y if crop.y0 <= b.y <= crop.y1 else None)
                if fy is None:   # outside the crop: not in the figure
                    continue
                ry = b.y if b.strip is None else crop.y0   # another gel's lanes run straight down from the crop's top
                y = self.px_view(0, fy).y()
                x0, x1 = gel.left(), gel.left() + gel.width() * 0.12
                if stack is not None and stack.side_by_side:
                    cols = self.side_tick_columns(b.strip, fy)
                    if cols is not None:
                        x0, x1 = cols
                elif g and 1 <= lad.lane <= g.count:
                    x0 = self.px_view(g.x(g.boundaries[lad.lane - 1], ry), fy).x()
                    x1 = self.px_view(g.x(g.boundaries[lad.lane], ry), fy).x()
                s = sel == ("tick", i)
                col = GRAY if (b.ignore or b.size is None) else TICK
                self._line(p, QPointF(x0, y), QPointF(x1, y), QColor(0, 0, 0, 90), 4 if s else 3)
                self._line(p, QPointF(x0, y), QPointF(x1, y), col, 2 if s else 1.25, dash=b.size is None)
                if b.ignore:
                    self._badge(p, "skip", QPointF(x1 + 16, y), GRAY, QColor(0, 0, 0))
                elif b.auto and b.size is not None:   # a guess until confirmed: outlined, with a question mark
                    self._badge(p, format_size(b.size) + "?", QPointF(x1 + 16, y), QColor(0, 0, 0, 0), TICK, outline=TICK)
                else:
                    self._badge(p, format_size(b.size) if b.size is not None else "–", QPointF(x1 + 14, y),
                                GRAY if b.size is None else TICK, QColor(0, 0, 0))
        # selected label
        if sel and sel[0] == "text":
            for t in l.texts:
                if t.role == sel[1]:
                    p.setPen(QPen(ACCENT, 1.5))
                    p.setBrush(QColor(61, 123, 246, 30))
                    if t.rotation:   # a label at an angle: its own rotated box
                        p.drawPolygon(QPolygonF([self.to_view(*c) for c in t.box]))
                    else:
                        p.drawRoundedRect(self._text_view(t), 3, 3)
        # band names
        if tool in ("names", "select"):
            for i in range(len(pr.annotations)):
                r = self.name_outline(i)
                if r is None:
                    continue
                s = sel == ("name", i)
                c = QColor(NAME)
                c.setAlphaF(1 if s else 0.8)
                p.setPen(QPen(c, 2 if s else 1.25))
                p.setBrush(Qt.BrushStyle.NoBrush)
                p.drawRoundedRect(r, 5, 5)
        # placing the unit label: where it would go
        h = self.hover
        if ws.placing_unit and h is not None:
            left = not (lad and lad.side == "right")
            edge = gel.left() if left else gel.right()
            self._line(p, QPointF(edge - 60 if left else edge, h.y()), QPointF(edge if left else edge + 60, h.y()),
                       QColor(255, 209, 26, 204), 1.25, dash=True)
            self._badge(p, lad.unit if lad else "kDa", QPointF(edge - 76 if left else edge + 76, h.y()), TICK,
                        QColor(0, 0, 0))
            return
        # previews under the cursor
        if h is None or self.drag is not None or not gel.adjusted(-1, -1, 1, 1).contains(h):
            return
        px = self.view_px(h)
        free = bool(self._modifiers() & Qt.KeyboardModifier.AltModifier)
        if tool == "lanes":
            if self.hit_divider(h) is None and self.hit_side_divider(h) is None:
                self._line(p, QPointF(h.x(), gel.top()), QPointF(h.x(), gel.bottom()), QColor(89, 204, 255, 153), 1, dash=True)
                self._circle(p, h, 4, QColor(89, 204, 255, 153), QColor(255, 255, 255, 178), 1)
        elif tool == "ladder":
            if self.hit_tick(h) is not None:
                return
            strip, y, fy = ws.snap_in_figure(px[0], px[1], free)
            vy = self.px_view(0, fy).y()
            ry = y if strip is None else crop.y0
            x0, x1 = h.x() - 40, h.x() + 40
            side = stack is not None and stack.side_by_side
            lane = g.lane_at(px[0], ry) if (g and not side) else None
            if side:   # where the tick will be: the ladder lane of the gel under the pointer
                x0, x1 = self.side_tick_columns(strip, fy) or (x0, x1)
            elif lane:
                x0 = self.px_view(g.x(g.boundaries[lane - 1], ry), fy).x()
                x1 = self.px_view(g.x(g.boundaries[lane], ry), fy).x()
            self._line(p, QPointF(x0, vy), QPointF(x1, vy), QColor(255, 209, 26, 191), 1.25, dash=True)
            s = ws.suggested_size(y, strip)
            if s is not None:
                self._badge(p, format_size(s), QPointF(x1 + 14, vy), QColor(255, 209, 26, 191), QColor(0, 0, 0))
        elif tool == "names":
            if self.hit_name(h) is not None:
                return
            vy = self.px_view(0, ws.snap_in_figure(px[0], px[1], free)[2]).y()
            side = "left" if (lad and lad.side == "right") else "right"
            ex = gel.right() if side == "right" else gel.left()
            d = 1 if side == "right" else -1
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(QColor(255, 102, 140, 204))
            p.drawPolygon(QPolygonF([QPointF(ex + d * 3, vy), QPointF(ex + d * 13, vy - 5), QPointF(ex + d * 13, vy + 5)]))
            self._line(p, QPointF(gel.left(), vy), QPointF(gel.right(), vy), QColor(255, 102, 140, 90), 1, dash=True)

    def name_outline(self, i: int) -> Optional[QRectF]:
        """The outline of band name i, in view points: around the name as the figure draws it, or a small mark at its row while it has
        no text. None when it isn't in the figure."""
        ws = self.ws
        l, stack = ws.shown_layout, ws.shown_stack
        if l is None or not 0 <= i < len(ws.project.annotations):
            return None
        a = ws.project.annotations[i]
        fy = stack.name_y(a.strip, a.y) if stack is not None else a.y
        if fy is None:
            return None
        t = next((t for t in l.texts if t.role == Role("annotation", i)), None)
        if t is not None:
            return self._text_view(t)
        gel, y = self.gel_view(), self.px_view(0, fy).y()
        return QRectF(gel.right() - 4 if a.side == "right" else gel.left() - 20, y - 7, 24, 14)

    # helpers
    def _draw_group(self, p: QPainter):
        """The lanes a group label is being put over; before that, the lane under the pointer where a drag would begin."""
        ws, lanes, faint, h = self.ws, self.group_lanes, False, self.hover
        if self.drag is not None and self.drag[0] == "group":
            lanes = tuple(sorted(self.drag[1:3]))
        if (lanes is None and self.drag is None and h is not None and ws.show_guides and ws.tool in ("lanes", "select")
                and QApplication.activePopupWidget() is None and self.hit_text(h) is None):
            lane = self.group_start(h)
            lanes, faint = None if lane is None else (lane, lane), True
        r = self.group_rect(*lanes) if lanes is not None else None
        if r is None:
            return

        def color(alpha: int) -> QColor:
            return QColor(ACCENT.red(), ACCENT.green(), ACCENT.blue(), alpha)
        p.setPen(QPen(color(115 if faint else 255), 1 if faint else 1.5))
        p.setBrush(color(26 if faint else 51))
        p.drawRoundedRect(r, 5, 5)
        a, b = lanes
        self._badge(p, "drag across lanes to group them" if faint else f"lane {a}" if a == b else f"lanes {a}–{b}",
                    QPointF(r.center().x(), r.top() - 11), color(191 if faint else 255), QColor(255, 255, 255))

    # ------------------------------------------------------------------------------------------------ groups over lanes

    def nearest_lane(self, pt: QPointF) -> Optional[int]:
        """The lane (numbered as the figure's) whose middle is nearest to pt, of those in view."""
        x = self.view_px(pt)[0]
        return min(((abs(c - x), i + 1) for i, c in enumerate(self.ws.lane_columns()) if c is not None), default=(0, None))[1]

    def group_start(self, pt: QPointF) -> Optional[int]:
        """The lane where a drag that begins at pt starts a group: above the gel, on a lane or group label or on nothing. None elsewhere."""
        gel, columns = self.gel_view(), self.ws.lane_columns()
        if not (pt.y() < gel.top() - 7 and gel.left() <= pt.x() <= gel.right()) or sum(c is not None for c in columns) < 2:
            return None   # (a divider's handle is at the gel's edge)
        r = self.group_rect(1, len(columns))
        if r is None or pt.y() <= r.top() - 40:
            return None
        t = self.hit_text(pt)
        return self.nearest_lane(pt) if t is None or t.role.kind in ("laneLabel", "groupLabel") else None

    def _begin_group(self, pt: QPointF) -> bool:
        lane = self.group_start(pt)
        if lane is None:
            return False
        t = self.hit_text(pt)
        self.ws.selection = None if t is None else ("text", t.role)
        self.press = None if t is None else (pt, ("text", t.role))   # a click edits it, a drag goes over the lanes (release tells them apart)
        self.drag = ("group", lane, lane, None if t is None else t.role)
        return True

    def group_rect(self, first: int, last: int) -> Optional[QRectF]:
        """The room over lanes first to last, from the gel up past the labels, in view points."""
        l, columns = self.ws.shown_layout, self.ws.lane_columns()
        if l is None or first < 1 or last > len(columns):
            return None
        over, every = [c for c in columns[first - 1:last] if c is not None], [c for c in columns if c is not None]
        if not over:
            return None
        gaps = sorted(b - a for a, b in zip(every, every[1:]))
        half = (gaps[len(gaps) // 2] if gaps else l.gel_rect.w / l.pt_per_px) / 2
        gel = self.gel_view()
        x0, x1 = max(gel.left(), self.px_view(over[0] - half, 0).x()), min(gel.right(), self.px_view(over[-1] + half, 0).x())
        labels = min((self._text_view(t).top() for t in l.texts if t.role.kind in ("laneLabel", "groupLabel", "rowName")), default=gel.top())
        top = min(labels - 5, gel.top() - 26)
        return QRectF(x0, top, max(x1 - x0, 1), gel.top() - 2 - top)

    def _text_view(self, t) -> QRectF:
        b = t.bounds
        return self.rect_view(b.x, b.y, b.w, b.h).adjusted(-3, -2, 3, 2)

    def _line(self, p: QPainter, a: QPointF, b: QPointF, color: QColor, width: float, dash: bool = False):
        pen = QPen(color, width)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        if dash:
            pen.setDashPattern([5 / max(width, 0.5), 4 / max(width, 0.5)])
        p.setPen(pen)
        p.drawLine(a, b)

    def _circle(self, p, c: QPointF, r: float, fill: QColor, stroke: QColor, width: float):
        p.setPen(QPen(stroke, width))
        p.setBrush(fill)
        p.drawEllipse(c, r, r)

    def _handle(self, p, c: QPointF, color: QColor):
        p.setPen(QPen(color, 1.25))
        p.setBrush(QColor(255, 255, 255))
        p.drawRoundedRect(QRectF(c.x() - 4, c.y() - 4, 8, 8), 2, 2)

    def _badge(self, p, s: str, c: QPointF, color: QColor, text_color: QColor, outline: Optional[QColor] = None):
        f = QFont(self.font())
        f.setPixelSize(10)
        f.setBold(True)
        fm = QFontMetricsF(f)
        w, h = fm.horizontalAdvance(s), fm.height()
        r = QRectF(c.x() - w / 2 - 6, c.y() - h / 2 - 2, w + 12, h + 4)
        p.setPen(QPen(outline, 1.25) if outline else Qt.PenStyle.NoPen)
        p.setBrush(color if color.alpha() > 0 else QColor(27, 27, 29, 220))
        p.drawRoundedRect(r, r.height() / 2, r.height() / 2)
        p.setFont(f)
        p.setPen(text_color)
        p.drawText(r, Qt.AlignmentFlag.AlignCenter, s)

    def _modifiers(self):
        return QApplication.keyboardModifiers()

    def tick_anchor(self, i: int) -> tuple[QPoint, bool]:
        """Where tick i's size editor opens: beside the ladder lane on the gel's side, past the size badge, so the whole
        lane stays free and the next band down can be clicked straight away. (Global point, opens to the right.)"""
        ws = self.ws
        lad = ws.project.ladder
        b = lad.bands[i]
        inward = lad.side != "right"   # a left ladder opens to the right
        gel = self.gel_view()
        x = gel.left() + gel.width() * 0.12 if inward else gel.right() - gel.width() * 0.12
        g = ws.geometry
        fy = ws.figure_y(b.strip, b.y)
        fy = b.y if fy is None else fy
        ry = b.y if b.strip is None else ws.crop.y0
        if ws.shown_stack is not None and ws.shown_stack.side_by_side:
            cols = self.side_tick_columns(b.strip, fy)
            if cols is not None:
                x = cols[1] if inward else cols[0]
        elif g and 1 <= lad.lane <= g.count:
            edge = g.boundaries[lad.lane if inward else lad.lane - 1]
            x = self.px_view(g.x(edge, ry), fy).x()
        x += 34 if inward else -34
        return self.mapToGlobal(QPoint(round(x), round(self.px_view(0, fy).y()))), inward

    # ------------------------------------------------------------------------------------------------ hit tests

    def hit_divider(self, pt: QPointF):
        ws = self.ws
        if ws.shown_layout is None:
            return None
        if ws.shown_stack is not None and ws.shown_stack.side_by_side:
            return None   # each gel's own dividers: hit_side_divider
        if ws.shown_stack is not None and ws.shown_stack.piece(None) is None:
            return None   # another gel on its own: the dividers are the lanes gel's
        crop, H = ws.crop, float(ws.image_h)
        best = None
        for i, d in enumerate(ws.project.lanes.dividers):
            if not self.shows_divider(d, crop, H):
                continue
            top = self.px_view(d.x_at(crop.y0, H), crop.y0)
            bot = self.px_view(d.x_at(crop.y1, H), crop.y1)
            dy = min(max(d.dot_y, crop.y0), crop.y1)
            dot = self.px_view(d.x_at(dy, H), dy)
            for q, part in ((top, "top"), (bot, "bottom"), (dot, "move")):
                dist = math.hypot(q.x() - pt.x(), q.y() - pt.y())
                if dist < 8 and (best is None or dist < best[2]):
                    best = (i, part, dist)
            dist = _seg_dist(pt, top, bot)
            if dist < 5 and (best is None or dist + 2 < best[2]):
                best = (i, "move", dist + 2)
        return (best[0], best[1]) if best else None

    def _on_another_gel(self, pt: QPointF, strip: Optional[int]) -> bool:
        """Side by side, the gels share their rows: a press on one gel never means a mark of another at the same height."""
        stack = self.ws.shown_stack
        if stack is None or not stack.side_by_side:
            return False
        x = self.view_px(pt)[0]
        return any(q.strip != strip and q.contains_x(x) for q in stack.pieces)

    def hit_side_divider(self, pt: QPointF):
        """Side by side, in the figure: (gel, index, part) of the divider of any gel nearest the point (its line, ends or dot)."""
        ws = self.ws
        stack = ws.shown_stack
        if ws.shown_layout is None or stack is None or not stack.side_by_side:
            return None
        best = None
        for q in stack.pieces:
            if self._on_another_gel(pt, q.strip):
                continue
            h = float(q.height)
            y0, y1 = q.source_top, q.source_bottom
            for i, d in enumerate(ws.project.lanes_of(q.strip).dividers):
                if not self.shows_divider(d, PixelRect(q.source_left, y0, q.source_right, y1), h):
                    continue
                top = self.px_view(*q.to_figure(d.x_at(y0, h), y0))
                bot = self.px_view(*q.to_figure(d.x_at(y1, h), y1))
                dy = min(max(d.dot_y, y0), y1)
                dot = self.px_view(*q.to_figure(d.x_at(dy, h), dy))
                for v, part in ((top, "top"), (bot, "bottom"), (dot, "move")):
                    dist = math.hypot(v.x() - pt.x(), v.y() - pt.y())
                    if dist < 8 and (best is None or dist < best[3]):
                        best = (q.strip, i, part, dist)
                dist = _seg_dist(pt, top, bot)
                if dist < 5 and (best is None or dist + 2 < best[3]):
                    best = (q.strip, i, "move", dist + 2)
        return best[:3] if best else None

    def hit_tick(self, pt: QPointF) -> Optional[int]:
        ws = self.ws
        lad = ws.project.ladder
        if lad is None or ws.shown_layout is None:
            return None
        gel = self.gel_view()
        g = ws.geometry
        crop = ws.crop
        stack = ws.shown_stack
        best = None
        for i, b in enumerate(lad.bands):
            fy = stack.figure_y(b.strip, b.y) if stack is not None else (b.y if crop.y0 <= b.y <= crop.y1 else None)
            if fy is None or self._on_another_gel(pt, b.strip):
                continue
            ry = b.y if b.strip is None else crop.y0
            y = self.px_view(0, fy).y()
            x0, x1 = gel.left() - 50, gel.left() + gel.width() * 0.15
            if stack is not None and stack.side_by_side:
                cols = self.side_tick_columns(b.strip, fy)
                q = stack.piece(b.strip)
                if cols is not None and q is not None:
                    # from its own gel's edge to past its size badge; the column of sizes left of the figure is one gel's only
                    labels = lad.side != "right" and ws.project.is_ladder_label_gel(b.strip, [r.strip for r in stack.pieces])
                    x0 = gel.left() - 50 if labels else min(self.px_view(q.left, fy).x(), cols[0] - 6)
                    x1 = cols[1] + 30
            elif g and 1 <= lad.lane <= g.count:
                x0 = min(gel.left() - 50, self.px_view(g.x(g.boundaries[lad.lane - 1], ry), fy).x())
                x1 = self.px_view(g.x(g.boundaries[lad.lane], ry), fy).x() + 30
                if lad.side == "right":
                    x1 = max(x1, gel.right() + 50)
            d = abs(pt.y() - y)
            if d < 6 and x0 <= pt.x() <= x1 and (best is None or d < best[1]):
                best = (i, d)
        return best[0] if best else None

    def hit_name(self, pt: QPointF) -> Optional[int]:
        if self.ws.shown_layout is None:
            return None
        gel = self.gel_view()
        stack = self.ws.shown_stack
        best = None
        for i, a in enumerate(self.ws.project.annotations):
            fy = stack.name_y(a.strip, a.y) if stack is not None else a.y
            if fy is None or self._on_another_gel(pt, a.strip):
                continue
            y = self.px_view(0, fy).y()
            in_x = (gel.right() - 16 < pt.x() < gel.right() + 140) if a.side == "right" else \
                (gel.left() - 140 < pt.x() < gel.left() + 16)
            d = abs(pt.y() - y)
            if in_x and d < 8 and (best is None or d < best[1]):
                best = (i, d)
        return best[0] if best else None

    def hit_text(self, pt: QPointF):
        """The figure text under view point pt: tested against the text's own box, which for a lane label standing at an
        angle is the rotated rectangle, not the bigger one around it."""
        l = self.ws.shown_layout
        if l is None:
            return None
        x, y = self.to_model(pt)
        sc = self.scale()
        return next((t for t in l.texts if t.contains(x, y, 3 / sc, 2 / sc)), None)

    # ------------------------------------------------------------------------------------------------ mouse

    def _global(self, pt: QPointF) -> QPoint:
        return self.mapToGlobal(QPoint(int(pt.x()) + 12, int(pt.y()) + 8))

    def mousePressEvent(self, e: QMouseEvent):
        self.setFocus()
        self.press = self.gel_press = None
        ws = self.ws
        if ws.typing_quick:   # typing in Quick labels: a step of its own, so giving up the drag can't take it back
            ws.finish_quick_labels(normalize=False)
        self.view_before = (self.zoom, QPointF(self.pan))
        if ws.working is None or ws.shown_layout is None or e.button() != Qt.MouseButton.LeftButton:
            return
        pt = e.position()
        if ws.tool == "pan" or self.space_down:
            self.drag = ("pan", pt, self.clamped(self.pan, self.scale()))
            self.setCursor(Qt.CursorShape.ClosedHandCursor)
            return
        if ws.tool == "straighten":
            q = self.to_model(pt)
            self.drag = ("level", q, q)
            self.update()
            return
        if ws.tool == "crop":
            self._begin_crop(pt)
            return
        if ws.tool == "measure":   # a band box on the gel under the click: picked up, or begun (see measure_canvas.py)
            self._press_box(pt, bool(e.modifiers() & Qt.KeyboardModifier.AltModifier))
            self.update()
            return
        if ws.placing_unit:   # "Place…" in the Ladder tab: this click sets the unit label's height
            ws.set_unit_y(self.view_px(pt)[1])
            self.update()
            return
        px = self.view_px(pt)
        gel = self.gel_view()
        in_gel = gel.adjusted(-2, -2, 2, 2).contains(pt)
        alt = bool(e.modifiers() & Qt.KeyboardModifier.AltModifier)
        tool = ws.tool
        if tool == "lanes" and ws.lanes_tool_off:   # (a project opened side by side with the lane tool still on)
            tool = "select"
        stack = ws.shown_stack
        # with several gels, the gel whose rows a click is in; only the Select tool chooses it (the other tools act on it, a
        # tick or a name belongs to it, and never change the chosen gel)
        under = None
        if stack is not None and (stack.has_strips or stack.side_by_side) and gel.top() <= pt.y() <= gel.bottom():
            under = stack.piece_at_figure_x(px[0], px[1])
            if tool == "select" and stack.has_strips and under is not None and under.strip != ws.active_strip:
                ws.choose_gel(under.strip)
        if tool == "lanes" and stack is not None and stack.side_by_side:
            # each gel has its own dividers, in its own pixels: a click on a gel chooses it and places or picks up one of its
            # dividers there, as on a single gel
            hit = self.hit_side_divider(pt)
            if hit is not None:
                k, i, part = hit
                if k != ws.active_strip:
                    ws.choose_gel(k)
                q = stack.piece(k)
                if alt:
                    ws.delete_divider(i)
                elif q is not None:
                    ws.selection = ("divider", i)
                    d = ws.lane_set.dividers[i]
                    self.drag = ("divider", i, part, type(d)(d.x_top, d.x_bottom, d.dot_y), q.to_piece(*px))
            elif self._begin_group(pt) or self._edit_label(pt):
                pass
            elif in_gel and under is not None:
                if under.strip != ws.active_strip:
                    ws.choose_gel(under.strip)
                gx, gy = under.to_piece(*px)
                rows = ws.lane_rows
                ws.add_divider(float(sround(gx)), float(sround(min(max(gy, rows[0]), rows[1]))))
                xs = [dd.x_top + dd.x_bottom for dd in ws.lane_set.dividers]
                i = min(range(len(xs)), key=lambda n: abs(xs[n] / 2 - sround(gx)))
                ws.selection = ("divider", i)
                d = ws.lane_set.dividers[i]
                self.drag = ("divider", i, "move", type(d)(d.x_top, d.x_bottom, d.dot_y), (gx, gy))
            else:
                ws.selection = None
            self.update()
            return
        if tool == "lanes":
            hit = self.hit_divider(pt)
            if hit is not None:
                i, part = hit
                if alt:
                    ws.delete_divider(i)
                else:
                    ws.selection = ("divider", i)
                    d = ws.project.lanes.dividers[i]
                    self.drag = ("divider", i, part, type(d)(d.x_top, d.x_bottom, d.dot_y), px)
            elif self._begin_group(pt) or self._edit_label(pt):
                pass
            elif in_gel:
                ws.add_divider(float(sround(px[0])), float(sround(min(max(px[1], ws.crop.y0), ws.crop.y1))))
                xs = [dd.x_top + dd.x_bottom for dd in ws.project.lanes.dividers]
                i = min(range(len(xs)), key=lambda k: abs(xs[k] / 2 - sround(px[0])))
                ws.selection = ("divider", i)
                d = ws.project.lanes.dividers[i]
                self.drag = ("divider", i, "move", type(d)(d.x_top, d.x_bottom, d.dot_y), px)
            else:
                ws.selection = None
        elif tool == "ladder":
            i = self.hit_tick(pt)
            if i is not None:
                ws.selection = ("tick", i)
                self.press = (pt, ("tick", i))
                self.drag = ("tick", i)
            elif self._edit_label(pt):
                pass
            elif in_gel or (gel.top() < pt.y() < gel.bottom() and abs(pt.x() - gel.left()) < 60):
                strip, y, _ = ws.snap_in_figure(px[0], px[1], alt)
                i = ws.add_tick(px[0], y, strip)
                ws.selection = ("tick", i)
                self.tick_editor.emit(i, self._global(pt))
            else:
                ws.selection = None
        elif tool == "names":
            i = self.hit_name(pt)
            if i is not None:
                ws.selection = ("name", i)
                self.press = (pt, ("name", i))
                self.drag = ("name", i)
            elif self._edit_label(pt):
                pass
            elif in_gel:
                strip, y, _ = ws.snap_in_figure(px[0], px[1], alt)
                i = ws.add_name(y, strip=strip, live=True)   # one step with the name typed for it
                ws.selection = ("name", i)
                self.name_editor.emit(i, self._global(pt))
            else:
                ws.selection = None
        elif tool == "select":
            hit = self.hit_divider(pt)
            if hit is not None:
                i, part = hit
                ws.selection = ("divider", i)
                d = ws.project.lanes.dividers[i]
                self.drag = ("divider", i, part, type(d)(d.x_top, d.x_bottom, d.dot_y), px)
            elif (i := self.hit_tick(pt)) is not None:
                ws.selection = ("tick", i)
                self.press = (pt, ("tick", i))
                self.drag = ("tick", i)
            elif (i := self.hit_name(pt)) is not None:
                ws.selection = ("name", i)
                self.press = (pt, ("name", i))
                self.drag = ("name", i)
            elif self._begin_group(pt) or self._edit_label(pt):
                pass
            elif in_gel and under is not None and stack.has_strips and not ws.shows_gel:
                # a click chose the gel under it; dragging moves it sideways, to line its lanes up under the dividers (side by
                # side, up and down against the gel with the lanes, which stays put). Not in a gel's own view: there is no other gel
                # to see it move against
                ws.selection = None
                if not stack.side_by_side or under.strip is not None:
                    self.gel_press = pt
                    self.drag = self._strip_drag(under, pt, px)
            else:
                ws.selection = None
        self.update()

    def _strip_drag(self, q, pt: QPointF, px: tuple[float, float]):
        """Holding gel q (a piece of the stack) at view point pt: its shift now, how many figure pixels a view point is, and
        the column of the gel that is under the pointer."""
        ws = self.ws
        k = q.strip
        s0 = ws.project.effective_main_shift if k is None else ws.project.strips[k - 1].shift
        per_px = 1 / (self.scale() * ws.shown_layout.pt_per_px)
        fitting = self.zoom is None   # the scale holds while the gel is held, even as the figure gets wider; it fits afterwards
        self.zoom = self.scale()
        return ("strip", k, s0, pt, per_px, 0.0 if q.side_by_side else q.to_piece(px[0], 0)[0], fitting)

    def mouseDoubleClickEvent(self, e: QMouseEvent):
        """Double-clicking a gel in the figure (Select tool) opens that gel on its own; above a lane without a label, that label."""
        ws = self.ws
        pt = e.position()
        if e.button() == Qt.MouseButton.LeftButton and ws.tool == "select" and not self.full_view and ws.shown_layout is not None:
            stack = ws.shown_stack
            if stack is not None and stack.has_strips and self.gel_view().adjusted(-2, -2, 2, 2).contains(pt):
                vp = self.view_px(pt)
                q = stack.piece_at_figure_x(vp[0], vp[1])
                if q is not None:
                    self.drag = self.press = None
                    ws.cancel_gesture()
                    ws.show_gel(q.strip)
                    return
            lane = self._lane_above(pt)
            if lane is not None and self.hit_text(pt) is None:
                self.lane_editor.emit(lane, self._global(pt))
                return
        super().mouseDoubleClickEvent(e)   # another press

    def _lane_above(self, pt: QPointF) -> Optional[int]:
        """The lane (numbered across all gels, side by side) under a point above the gel."""
        ws = self.ws
        gel = self.gel_view()
        if not (pt.y() < gel.top() and gel.left() < pt.x() < gel.right()):
            return None
        x, stack = self.view_px(pt)[0], ws.shown_stack
        if stack is not None and stack.side_by_side:
            centers, width = ws.project.figure_lanes(stack)
            near = min(((abs(c - x), i + 1) for i, c in enumerate(centers) if c is not None), default=None)
            return near[1] if near is not None and near[0] <= width else None
        return ws.geometry.lane_at(x, ws.crop.y0) if ws.geometry is not None else None

    def _edit_label(self, pt: QPointF) -> bool:
        """One click on a figure label opens its editor, whatever the tool."""
        t = self.hit_text(pt)
        if t is None:
            return False
        ws = self.ws
        role = t.role
        if role.kind == "ladderLabel":
            if not ws.project.ladder or role.a >= len(ws.project.ladder.bands):
                return False
            ws.selection = ("tick", role.a)
            self.tick_editor.emit(role.a, self._global(pt))
        elif role.kind == "annotation":
            if role.a >= len(ws.project.annotations):
                return False
            ws.selection = ("name", role.a)
            self.name_editor.emit(role.a, self._global(pt))
        elif role.kind == "ladderUnit":
            # a click edits the unit, a drag moves it up or down (release tells them apart)
            ws.selection = ("text", role)
            self.press = (pt, ("text", role))
            self.drag = ("unit", ws.shown_layout.pixel(t.bounds.mid_x, t.bounds.mid_y)[1], pt)
        else:
            ws.selection = ("text", role)
            self._open_text(role, pt)
        return True

    def _open_text(self, role, pt: QPointF) -> None:
        """The editor of a figure label, right below it (or by pt, where it was pressed)."""
        t = next((t for t in self.ws.shown_layout.texts if t.role == role), None)
        r = self._text_view(t) if t is not None and role.kind != "ladderUnit" else None
        self.text_editor.emit(role, self._global(pt) if r is None else self.mapToGlobal(QPoint(int(r.left()), int(r.bottom()) + 6)))

    def mouseMoveEvent(self, e: QMouseEvent):
        pt = e.position()
        self.hover = pt
        ws = self.ws
        if self.press is not None and math.hypot(pt.x() - self.press[0].x(), pt.y() - self.press[0].y()) > 3:
            self.press = None   # it's a drag, not a click
        d = self.drag
        alt = bool(e.modifiers() & Qt.KeyboardModifier.AltModifier)
        if d is None:
            self.update_cursor()
            self.update()
            return
        if d[0] == "pan":
            start, sp = d[1], d[2]
            self.pan = self.clamped(QPointF(sp.x() + pt.x() - start.x(), sp.y() + pt.y() - start.y()), self.scale())
        elif d[0] == "divider":
            _, i, part, start, spx = d
            px = self.view_px(pt)
            stack = ws.shown_stack
            if stack is not None and stack.side_by_side and stack.piece(ws.lane_gel) is not None:
                px = stack.piece(ws.lane_gel).to_piece(*px)   # the figure, side by side: that gel's own pixels
            if part == "move":
                rows = ws.lane_rows
                dot = min(max(px[1], rows[0]), rows[1])
                ws.drag_divider(i, start, "move", float(sround(px[0] - spx[0])), float(sround(dot)))
            else:
                ws.drag_divider(i, start, part, float(sround(px[0])))
        elif d[0] == "tick":
            px = self.view_px(pt)
            lad = ws.project.ladder
            lane_x = ws.project.lanes.centers[lad.lane - 1] if lad and 1 <= lad.lane <= len(ws.project.lanes.centers) else px[0]
            ws.drag_tick(d[1], lane_x, px[1], alt)
        elif d[0] == "name":
            px = self.view_px(pt)
            a = ws.project.annotations[d[1]] if d[1] < len(ws.project.annotations) else None
            centers = ws.project.lanes.centers   # snaps in the lane next to the edge the name is on
            edge = (centers[0] if a is not None and a.side == "left" else centers[-1]) if centers else px[0]
            ws.drag_name(d[1], edge, px[1], alt)
        elif d[0] == "crop":
            r = self._crop_rect(d[1], d[2], d[3], self.to_model(pt))
            if ws.active_strip is not None:
                ws.live_strip_crop(r)
            else:
                ws.live_crop(r)
        elif d[0] == "strip":
            _, k, s0, start, per_px, column, _fitting = d
            if self.gel_press is not None:
                if math.hypot(pt.x() - self.gel_press.x(), pt.y() - self.gel_press.y()) <= 3:   # still a click
                    return
                self.gel_press = None
            if ws.project.is_side_by_side:   # vertical: the gel follows the pointer up and down
                ws.live_strip_shift(k, s0 - ws.strip_scale(k) * (pt.y() - start.y()) * per_px)
                self.update()
                return
            ws.live_strip_shift(k, s0 - ws.strip_scale(k) * (pt.x() - start.x()) * per_px)
            # the figure may have moved on the page (it starts at the leftmost column any gel keeps, and the gel with the lanes
            # holds still while the others move): slide the view so the gel's column is under the pointer again, which also
            # keeps the gels that didn't move where they were on screen
            piece = ws.shown_stack.piece(k) if ws.shown_stack else None
            if piece is not None and ws.shown_layout is not None:
                at = self.px_view(piece.to_figure(column, 0)[0], 0)
                now = self.clamped(self.pan, self.scale())
                self.pan = QPointF(now.x() + pt.x() - at.x(), now.y())
        elif d[0] == "box":
            self.drag = ("box", self._box_dragged(d[1], pt))
        elif d[0] == "level":
            self.drag = ("level", d[1], self.to_model(pt))
        elif d[0] == "group":
            lane = self.nearest_lane(pt)
            if self.press is None and lane is not None:
                self.drag = ("group", d[1], lane, d[3])
        elif d[0] == "unit" and self.press is None:
            ws.move_unit(d[1] + (pt.y() - d[2].y()) / (self.scale() * ws.shown_layout.pt_per_px))
        self.update()

    def mouseReleaseEvent(self, e: QMouseEvent):
        ws = self.ws
        d = self.drag
        self.drag = None
        if d is not None:
            kind = d[0]
            if kind == "divider":
                ws.selection = ("divider", ws.end_divider_drag(d[1]))   # the dividers may have changed places
            elif kind == "tick":
                ws.selection = ("tick", ws.end_tick_drag(d[1]))
            elif kind == "name":
                ws.end_gesture("Move Band Name")
            elif kind == "crop":
                ws.end_gesture("Crop" if ws.active_strip is None else "Gel Crop")
            elif kind == "strip":
                ws.end_gesture("Line Up Gel")
                if d[6]:   # it was fitting before the press: it fits the figure as it is now, from where it was panned to if no gel moved
                    if self.gel_press is None:
                        self.fit()
                    else:
                        self.zoom = None
            elif kind == "box":
                self._box_released(d[1])
            elif kind == "level":
                ws.straighten(d[1], d[2])
            elif kind == "unit":
                ws.end_gesture("Move Unit Label")
            elif kind == "group":
                if d[1] != d[2]:
                    self.press = None
                    self.group_editor.emit(min(d[1], d[2]), max(d[1], d[2]))
                elif d[3] is not None and self.press is None:   # a click with a little shake
                    self.press = (e.position(), ("text", d[3]))
        if self.press is not None:   # pressed and let go without moving: edit it
            pt, target = self.press
            self.press = None
            if target[0] == "tick":
                self.tick_editor.emit(target[1], self._global(pt))
            elif target[0] == "name":
                self.name_editor.emit(target[1], self._global(pt))
            elif target[0] == "text":
                self._open_text(target[1], pt)
        self.update_cursor()
        self.update()

    def cancel_drag(self) -> bool:
        """Gives up a drag that is still held, if there is one: what it changed goes back, and moving or letting go of the mouse does
        nothing."""
        d, self.drag = self.drag, None
        if d is None:
            return False
        self.press = self.gel_press = None
        if d[0] in ("strip", "pan"):
            self.zoom, self.pan = self.view_before
        ws = self.ws
        ws.cancel_gesture()
        if ws.selection and ws.selection[0] == "box" and ws.selected_box() is None:
            ws.selection = None
        self.update_cursor()
        self.update()
        return True

    def leaveEvent(self, _e):
        self.hover = None
        self.update()

    def wheelEvent(self, e: QWheelEvent):
        pt = e.position()
        if e.modifiers() & Qt.KeyboardModifier.ControlModifier:
            dy = e.angleDelta().y() / 120 if e.angleDelta().y() else e.pixelDelta().y() / 40
            self.zoom_by(math.exp(dy * 0.15), pt)
            return
        if self.zoom is None:
            self.zoom = self.fit_scale()
        delta = e.pixelDelta() if not e.pixelDelta().isNull() else e.angleDelta() / 3
        now = self.clamped(self.pan, self.scale())
        self.pan = self.clamped(QPointF(now.x() + delta.x(), now.y() + delta.y()), self.scale())
        self.update()

    def event(self, e):
        if e.type() == QEvent.Type.NativeGesture and e.gestureType() == Qt.NativeGestureType.ZoomNativeGesture:
            self.zoom_by(1 + e.value(), e.position())
            return True
        if e.type() == QEvent.Type.Gesture:
            g = e.gesture(Qt.GestureType.PinchGesture)
            if g is not None:
                self.zoom_by(g.scaleFactor(), self.mapFromGlobal(g.centerPoint().toPoint()).toPointF())
                return True
        return super().event(e)

    # ------------------------------------------------------------------------------------------------ keys

    def keyPressEvent(self, e: QKeyEvent):
        ws = self.ws
        k = e.key()
        if k == Qt.Key.Key_Space and not e.isAutoRepeat():
            self.space_down = True
            self.setCursor(Qt.CursorShape.OpenHandCursor)
            return
        if k == Qt.Key.Key_Escape:
            if self.cancel_drag():   # only the drag: the tool stays
                return
            if ws.placing_unit:
                ws.placing_unit = False
            elif ws.tool == "crop":   # the crop goes back to what it was when the tool began
                ws.cancel_crop()
                return
            else:
                ws.selection = None
            self.update()
            self.update_cursor()
            return
        if k in (Qt.Key.Key_Return, Qt.Key.Key_Enter) and ws.tool in FULL_IMAGE_TOOLS:
            ws.set_tool("select")
            return
        if k in (Qt.Key.Key_Left, Qt.Key.Key_Right, Qt.Key.Key_Up, Qt.Key.Key_Down):
            step = 10 if e.modifiers() & Qt.KeyboardModifier.ShiftModifier else 1   # a pixel at a time (Shift: ten)
            self._nudge({Qt.Key.Key_Left: -step, Qt.Key.Key_Right: step}.get(k, 0), {Qt.Key.Key_Up: -step, Qt.Key.Key_Down: step}.get(k, 0))
            return
        if k in (Qt.Key.Key_Delete, Qt.Key.Key_Backspace) and ws.selection and ws.tool_shows(ws.selection):
            kind, i = ws.selection   # (never something the canvas isn't showing)
            if kind == "divider":
                ws.delete_divider(i)
            elif kind == "tick":
                ws.delete_tick(i)
            elif kind == "name":
                ws.delete_name(i)
            elif kind == "box" and ws.selected_box() == i:
                ws.delete_box(i)
            return
        super().keyPressEvent(e)   # tool keys are window shortcuts now (keys.py), so they work off the canvas too

    def _nudge(self, dx: int, dy: int) -> None:
        """An arrow key: the selected divider, tick, name or box; with nothing selected the chosen gel, as a drag with the Select tool
        does."""
        ws = self.ws
        p = ws.project
        if ws.selection is not None:
            kind, i = ws.selection
            if not ws.tool_shows(ws.selection):   # it can't be seen: it isn't moved
                return
            if kind == "divider" and dx and i < len(ws.lane_set.dividers):
                d = ws.lane_set.dividers[i]
                ws.drag_divider(i, type(d)(d.x_top, d.x_bottom, d.dot_y), "move", float(dx), d.dot_y)
                ws.selection = ("divider", ws.end_divider_drag(i, "Nudge Lane Divider"))
            elif kind == "tick" and dy and p.ladder is not None and i < len(p.ladder.bands):
                ws.move_tick(i, p.ladder.bands[i].y + dy)
                ws.selection = ("tick", ws.end_tick_drag(i, "Nudge Ladder Tick"))
            elif kind == "name" and dy and i < len(p.annotations):
                ws.move_name(i, p.annotations[i].y + dy)
                ws.end_gesture("Nudge Band Name")
            elif kind == "box" and ws.selected_box() is not None:
                ws.nudge_box(ws.selected_box(), dx, dy)
            return
        if ws.tool != "select" or ws.shows_gel or not p.strips:
            return
        # left and right move the chosen gel, the one with the lanes too (its dividers, labels, ticks and names go with it);
        # side by side, up and down move the chosen gel against the gel with the lanes
        if p.is_side_by_side:
            if dy:
                ws.nudge_active_gel_rows(dy)
        elif dx:
            ws.nudge_active_gel(dx)

    def keyReleaseEvent(self, e: QKeyEvent):
        if e.key() == Qt.Key.Key_Space and not e.isAutoRepeat():
            self.space_down = False
            self.update_cursor()
            return
        super().keyReleaseEvent(e)

    def update_cursor(self):
        ws = self.ws
        if self.space_down or ws.tool == "pan":
            self.setCursor(Qt.CursorShape.OpenHandCursor)
            return
        if ws.tool in FULL_IMAGE_TOOLS or ws.placing_unit:
            self.setCursor(Qt.CursorShape.CrossCursor)
            return
        if ws.tool == "measure":
            self.setCursor(self._box_cursor(self.hover))
            return
        h = self.hover
        if ws.shown_layout is None or h is None:
            self.setCursor(Qt.CursorShape.ArrowCursor)
            return
        in_gel = self.gel_view().contains(h)
        if ws.tool == "lanes":
            hit = self.hit_divider(h) or (self.hit_side_divider(h) or (None, None, None))[1:]
            if hit and hit[0] is not None:
                self.setCursor(Qt.CursorShape.SizeHorCursor if hit[1] == "move" else Qt.CursorShape.CrossCursor)
            elif self.hit_text(h):
                self.setCursor(Qt.CursorShape.PointingHandCursor)
            else:
                self.setCursor(Qt.CursorShape.CrossCursor if in_gel else Qt.CursorShape.ArrowCursor)
        elif ws.tool in ("ladder", "names"):
            if self.hit_tick(h) is not None or self.hit_name(h) is not None:
                self.setCursor(Qt.CursorShape.SizeVerCursor)
            elif self.hit_text(h):
                self.setCursor(Qt.CursorShape.PointingHandCursor)
            else:
                self.setCursor(Qt.CursorShape.CrossCursor if in_gel else Qt.CursorShape.ArrowCursor)
        else:
            if self.hit_divider(h):
                self.setCursor(Qt.CursorShape.SizeHorCursor)
            elif self.hit_tick(h) is not None or self.hit_name(h) is not None:
                self.setCursor(Qt.CursorShape.SizeVerCursor)
            elif self.hit_text(h):
                self.setCursor(Qt.CursorShape.PointingHandCursor)
            else:
                self.setCursor(Qt.CursorShape.ArrowCursor)

    # ------------------------------------------------------------------------------------------------ crop

    def _begin_crop(self, pt: QPointF):
        ws = self.ws
        c = ws.active_strip_rect or ws.crop
        r = self.rect_view(c.x0, c.y0, c.width, c.height)
        q = self.to_model(pt)
        t = 9
        nl, nr = abs(pt.x() - r.left()) < t, abs(pt.x() - r.right()) < t
        nt, nb = abs(pt.y() - r.top()) < t, abs(pt.y() - r.bottom()) < t
        in_y = r.top() - t < pt.y() < r.bottom() + t
        in_x = r.left() - t < pt.x() < r.right() + t
        if nl and nt:
            h = "tl"
        elif nr and nt:
            h = "tr"
        elif nl and nb:
            h = "bl"
        elif nr and nb:
            h = "br"
        elif nl and in_y:
            h = "l"
        elif nr and in_y:
            h = "r"
        elif nt and in_x:
            h = "t"
        elif nb and in_x:
            h = "b"
        else:
            h = "move" if r.contains(pt) else "new"
        self.drag = ("crop", h, PixelRect(c.x0, c.y0, c.x1, c.y1), q)

    def _crop_rect(self, h: str, r0: PixelRect, s, q) -> PixelRect:
        dx, dy = float(sround(q[0] - s[0])), float(sround(q[1] - s[1]))
        r = PixelRect(r0.x0, r0.y0, r0.x1, r0.y1)
        if h == "new":
            return PixelRect(sround(min(s[0], q[0])), sround(min(s[1], q[1])), sround(max(s[0], q[0])), sround(max(s[1], q[1])))
        if h == "move":
            W, H = (float(v) for v in self.ws.active_size)
            mx, my = min(max(dx, -r0.x0), W - r0.x1), min(max(dy, -r0.y0), H - r0.y1)
            return PixelRect(r0.x0 + mx, r0.y0 + my, r0.x1 + mx, r0.y1 + my)
        if "l" in h:
            r.x0 += dx
        if "r" in h:
            r.x1 += dx
        if "t" in h:
            r.y0 += dy
        if "b" in h:
            r.y1 += dy
        return r


def _seg_dist(p: QPointF, a: QPointF, b: QPointF) -> float:
    dx, dy = b.x() - a.x(), b.y() - a.y()
    l2 = dx * dx + dy * dy
    if l2 <= 0:
        return math.hypot(p.x() - a.x(), p.y() - a.y())
    t = max(0.0, min(1.0, ((p.x() - a.x()) * dx + (p.y() - a.y()) * dy) / l2))
    return math.hypot(p.x() - (a.x() + t * dx), p.y() - (a.y() + t * dy))
