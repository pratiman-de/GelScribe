"""Line icons for the tool palette, drawn with Qt so they look the same on every system."""
from __future__ import annotations

from PySide6.QtCore import QPointF, QRectF, Qt
from PySide6.QtGui import QColor, QIcon, QPainter, QPainterPath, QPen, QPixmap, QPolygonF

from . import theme


def _make(draw, color=None, size=40) -> QIcon:
    color = color or theme.C["icon"]   # drawn for the current look; windows redraw them when it changes
    icon = QIcon()
    for c, mode in ((color, QIcon.Mode.Normal), ("#ffffff", QIcon.Mode.Selected)):
        pm = QPixmap(size, size)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.scale(size / 20, size / 20)
        pen = QPen(QColor(c), 1.5)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        p.setBrush(Qt.BrushStyle.NoBrush)
        draw(p, QColor(c))
        p.end()
        icon.addPixmap(pm, mode)
        icon.addPixmap(pm, QIcon.Mode.Normal, QIcon.State.On) if mode == QIcon.Mode.Selected else None
    return icon


def _select(p, c):
    path = QPainterPath()
    path.moveTo(6, 3)
    path.lineTo(6, 16)
    path.lineTo(9.2, 12.8)
    path.lineTo(11.5, 17.5)
    path.lineTo(13.5, 16.6)
    path.lineTo(11.2, 12)
    path.lineTo(15.5, 12)
    path.closeSubpath()
    p.setBrush(c)
    p.drawPath(path)


def _lanes(p, c):
    p.drawRoundedRect(QRectF(3, 4, 14, 12), 2, 2)
    p.drawLine(QPointF(7.7, 4), QPointF(7.7, 16))
    p.drawLine(QPointF(12.3, 4), QPointF(12.3, 16))


def _ladder(p, c):
    p.drawRoundedRect(QRectF(3, 7, 14, 6), 1.5, 1.5)
    for x in (6, 9, 12, 15):
        p.drawLine(QPointF(x, 7), QPointF(x, 9.5 if x % 2 else 10.5))


def _names(p, c):
    path = QPainterPath()
    path.moveTo(3.5, 4)
    path.lineTo(10, 4)
    path.lineTo(16.5, 10.5)
    path.lineTo(10.5, 16.5)
    path.lineTo(3.5, 9.5)
    path.closeSubpath()
    p.drawPath(path)
    p.drawEllipse(QPointF(7, 7.4), 1.2, 1.2)


def _measure(p, c):
    p.drawLine(QPointF(3, 16.5), QPointF(17, 16.5))
    for x, top in ((4.5, 9.5), (8.5, 4), (12.5, 7.5)):
        p.drawRoundedRect(QRectF(x, top, 3, 14 - top), 0.8, 0.8)


def _crop(p, c):
    p.drawPolyline(QPolygonF([QPointF(6, 2.5), QPointF(6, 14), QPointF(17.5, 14)]))
    p.drawPolyline(QPolygonF([QPointF(2.5, 6), QPointF(14, 6), QPointF(14, 17.5)]))


def _straighten(p, c):
    p.drawLine(QPointF(3, 16), QPointF(17, 16))
    p.drawLine(QPointF(3, 16), QPointF(14, 6))
    path = QPainterPath()
    path.arcMoveTo(QRectF(-3, 10, 12, 12), 0)
    path.arcTo(QRectF(-3, 10, 12, 12), 0, 42)
    p.drawPath(path)


def _pan(p, c):
    for a, b in (((10, 2.5), (10, 17.5)), ((2.5, 10), (17.5, 10))):
        p.drawLine(QPointF(*a), QPointF(*b))
    for tip, d in (((10, 2.5), (0, 1)), ((10, 17.5), (0, -1)), ((2.5, 10), (1, 0)), ((17.5, 10), (-1, 0))):
        x, y = tip
        dx, dy = d
        p.drawLine(QPointF(x, y), QPointF(x + dx * 2.5 + dy * 2.2, y + dy * 2.5 + dx * 2.2))
        p.drawLine(QPointF(x, y), QPointF(x + dx * 2.5 - dy * 2.2, y + dy * 2.5 - dx * 2.2))


def _text(p, c):
    f = p.font()
    f.setPixelSize(9)
    f.setBold(True)
    p.setFont(f)
    p.drawText(QRectF(1, 6, 9, 10), Qt.AlignmentFlag.AlignCenter, "a")
    f.setPixelSize(13)
    p.setFont(f)
    p.drawText(QRectF(8, 3, 11, 14), Qt.AlignmentFlag.AlignCenter, "A")


def _snap(p, c):
    p.drawEllipse(QPointF(10, 10), 5.5, 5.5)
    for a, b in (((10, 2), (10, 6)), ((10, 14), (10, 18)), ((2, 10), (6, 10)), ((14, 10), (18, 10))):
        p.drawLine(QPointF(*a), QPointF(*b))


def _contrast(p, c):
    p.drawEllipse(QPointF(10, 10), 6.5, 6.5)
    path = QPainterPath()
    path.moveTo(10, 3.5)
    path.arcTo(QRectF(3.5, 3.5, 13, 13), 90, 180)
    path.closeSubpath()
    p.setBrush(c)
    p.drawPath(path)


def _eye(p, c):
    path = QPainterPath()
    path.moveTo(2.5, 10)
    path.quadTo(10, 2.5, 17.5, 10)
    path.quadTo(10, 17.5, 2.5, 10)
    p.drawPath(path)
    p.drawEllipse(QPointF(10, 10), 2.4, 2.4)


def _eye_off(p, c):
    _eye(p, c)
    p.drawLine(QPointF(4, 16), QPointF(16, 4))


def _photo(p, c):
    p.setOpacity(0.5)
    p.drawRoundedRect(QRectF(2.5, 4, 15, 12), 2, 2)
    p.drawEllipse(QPointF(7, 8), 1.4, 1.4)
    p.drawPolyline(QPolygonF([QPointF(3.5, 14.5), QPointF(8, 11), QPointF(10.5, 13), QPointF(13.5, 9.5), QPointF(17, 13)]))


def _plus(p, c):
    p.drawLine(QPointF(10, 4), QPointF(10, 16))
    p.drawLine(QPointF(4, 10), QPointF(16, 10))


def _minus(p, c):
    p.drawLine(QPointF(4, 10), QPointF(16, 10))


def _figures(p, c):
    p.drawRoundedRect(QRectF(2.5, 4, 15, 12), 2, 2)
    p.drawLine(QPointF(7.5, 4), QPointF(7.5, 16))
    for y in (7, 9.5, 12):
        p.drawLine(QPointF(4.4, y), QPointF(5.6, y))


def _inspector(p, c):
    p.drawRoundedRect(QRectF(2.5, 4, 15, 12), 2, 2)
    p.drawLine(QPointF(12.5, 4), QPointF(12.5, 16))
    for y in (7, 9.5, 12):
        p.drawLine(QPointF(14.4, y), QPointF(15.6, y))


def _copy(p, c):
    p.drawRoundedRect(QRectF(3, 3, 9.5, 11), 1.5, 1.5)
    p.drawPolyline(QPolygonF([QPointF(15, 6.5), QPointF(17, 6.5), QPointF(17, 17), QPointF(7.5, 17), QPointF(7.5, 16)]))


def _export(p, c):
    p.drawPolyline(QPolygonF([QPointF(7, 8), QPointF(4, 8), QPointF(4, 17), QPointF(16, 17), QPointF(16, 8), QPointF(13, 8)]))
    p.drawLine(QPointF(10, 12.5), QPointF(10, 2.5))
    p.drawPolyline(QPolygonF([QPointF(7, 5.5), QPointF(10, 2.5), QPointF(13, 5.5)]))


def _check(p, c):
    p.setPen(QPen(QColor(theme.C["ok"]), 2.2, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
    p.drawPolyline(QPolygonF([QPointF(4, 10.5), QPointF(8.5, 15), QPointF(16, 5.5)]))


def _warn(p, c):
    p.setPen(QPen(QColor(theme.C["warn"]), 1.6, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
    p.drawPolygon(QPolygonF([QPointF(10, 3), QPointF(18, 16.5), QPointF(2, 16.5)]))
    p.drawLine(QPointF(10, 8), QPointF(10, 11.5))
    p.drawPoint(QPointF(10, 14))


def _sliders(p, c):
    for y, x in ((5, 13), (10, 7), (15, 12)):
        p.drawLine(QPointF(3, y), QPointF(17, y))
        p.save()
        p.setBrush(c)
        p.drawEllipse(QPointF(x, y), 1.9, 1.9)
        p.restore()


def _chevron_right(p, c):
    p.drawPolyline(QPolygonF([QPointF(7, 4), QPointF(13, 10), QPointF(7, 16)]))


def _chevron_down(p, c):
    p.drawPolyline(QPolygonF([QPointF(4, 7), QPointF(10, 13), QPointF(16, 7)]))


TOOL_ICONS = {"select": _select, "lanes": _lanes, "ladder": _ladder, "names": _names, "measure": _measure, "crop": _crop,
              "straighten": _straighten, "pan": _pan}


def tool_icon(tool: str) -> QIcon:
    return _make(TOOL_ICONS[tool])


def icon(name: str) -> QIcon:
    return _make({"text": _text, "snap": _snap, "contrast": _contrast, "eye": _eye, "eye_off": _eye_off, "photo": _photo, "plus": _plus,
                  "minus": _minus, "figures": _figures, "inspector": _inspector, "copy": _copy, "export": _export, "check": _check,
                  "warn": _warn, "sliders": _sliders, "chevron_right": _chevron_right, "chevron_down": _chevron_down, **TOOL_ICONS}[name])
