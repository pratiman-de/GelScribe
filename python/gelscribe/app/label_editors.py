"""Opening the small editors over the canvas (a tick's size, a band name, a label), and what becomes of the text: it is kept however the
editor closes, except with Esc, and Tab keeps it and goes on to the next of its kind."""
from __future__ import annotations

from typing import Optional

from PySide6.QtCore import QPoint, QPointF, QRectF

from ..core import ops
from ..core.model import Role
from .editors import NameEditor, Popup, TextEditor, TickEditor

KIND_TITLES = {"title": "Title", "rowName": "Row title", "laneLabel": "Lane label", "groupLabel": "Group label",
               "ladderUnit": "Ladder unit", "ladderLabel": "Ladder size", "annotation": "Band name"}


class LabelEditors:
    """One per window. A place is what an editor is open on: ("tick", band), ("name", index), ("lane", row, lane) or
    ("group", row, group); row None: a lane label in a figure that has no row of them yet."""

    def __init__(self, window, canvas, ws):
        self.window, self.canvas, self.ws = window, canvas, ws
        self.open: Optional[Popup] = None
        self.place: Optional[tuple] = None

    def finish(self, keeping: bool = True) -> None:
        """Closes the open editor, if there is one, with what was typed kept."""
        if self.open is not None:
            self.open.finish(keeping)

    def _show(self, ed: Popup, place: Optional[tuple]) -> Popup:
        self.finish()
        self.open, self.place = ed, place
        ed.on_closed = self._closed
        if place is not None:
            ed.on_tab = self.next
        return ed

    def _closed(self, ed: Popup) -> None:
        if self.open is ed:
            self.open = self.place = self.canvas.group_lanes = None
        self.canvas.setFocus()
        self.canvas.update()

    # ------------------------------------------------------------------------------------------------ the three editors

    def tick(self, i: int) -> None:
        ws = self.ws
        lad = ws.project.ladder
        if not lad or not 0 <= i < len(lad.bands):
            return
        b = lad.bands[i]
        sizes, unit = ws.ladder_sizes, lad.unit or (ws.preset.unit if ws.preset else "kDa")
        likely = b.size if b.size is not None else ws.suggested_size(b.y - 0.001, b.strip)
        ed = TickEditor(self.window, b.size, b.auto, likely, sizes, unit, lambda s: ws.set_tick(i, s),
                        lambda: ws.set_tick(i, None, ignore=True), lambda: ws.delete_tick(i), skipped=b.ignore)
        self._show(ed, ("tick", i))
        ed.show_beside(*self.canvas.tick_anchor(i))   # not below the band: that's where the next click goes

    def name(self, i: int, at: QPoint) -> None:
        """A name just added by a click is still part of an open step, which the text typed for it completes. Left without text it goes
        again, and so does the step."""
        ws = self.ws
        if not 0 <= i < len(ws.project.annotations):
            return
        a = ws.project.annotations[i]
        role = Role("annotation", i)
        new = ws.adding_name

        def remove():
            if ws.adding_name:
                ws.cancel_gesture()
                ws.selection = None
            else:
                ws.delete_name(i)

        def commit(text, marker):
            if not text.strip():
                remove()
                return
            if ws.adding_name:
                ws.name_added(i, text, marker)
            elif i < len(ws.project.annotations) and (text, marker) != (ws.project.annotations[i].text, ws.project.annotations[i].marker):
                def fn(an):
                    an.text, an.marker = text, marker
                ws.update_name(i, fn)
            ws.remember_name(text)

        ed = NameEditor(self.window, a.text, a.marker, ws.project.style.size_for(role), ws.recent_names, commit,
                        lambda v: ws.set_label_size(v, role), remove, ws.forget_name, new=new)
        self._show(ed, ("name", i))
        ed.show_at(at)

    def text(self, role: Role, at: QPoint) -> None:
        ws = self.ws
        scope = ("the title" if role.kind == "title" else
                 "this label only" if role.size_key else "all " + ("ladder sizes" if role.kind.startswith("ladder")
                                                                   else "labels of this kind"))
        place = {"laneLabel": ("lane", role.a, role.b), "groupLabel": ("group", role.a, role.b)}.get(role.kind)
        ed = TextEditor(self.window, KIND_TITLES.get(role.kind, "Label"), ws.text_for(role), ws.project.style.size_for(role),
                        scope, lambda v: ws.set_text(role, v), lambda v: ws.set_label_size(v, role), has_next=place is not None)
        self._show(ed, place)
        ed.show_at(at)

    def lane_label(self, lane: int, at: QPoint) -> None:
        """The label of a lane that has none: in the figure's row of lane labels, or in a new one."""
        ws = self.ws
        r = next((i for i, row in enumerate(ws.project.rows) if row.type == "lanes"), None)
        if r is not None:
            self.text(Role("laneLabel", r, lane), at)
            return
        ed = TextEditor(self.window, f"Lane {lane} label", "", ws.project.style.size_for_kind("laneLabel"), "all lane labels",
                        lambda v: ws.set_lane_label(lane, v), lambda v: ws.set_kind_size(v, "laneLabel"), has_next=True)
        self._show(ed, ("lane", None, lane))
        ed.show_at(at)

    def group(self, first: int, last: int) -> None:
        """Asks for the text of a group over lanes first to last, which stay marked meanwhile; the group is made when there is one
        (ops.place_group finds its row)."""
        ws, r = self.ws, self.canvas.group_rect(first, last)
        if r is None:
            return

        def commit(text):
            if text.strip():
                ws.edit("Add Group", lambda p: ops.place_group(p, text.strip(), first, last))

        ws.selection = None
        ed = TextEditor(self.window, f"Group over lanes {first}–{last}", "", ws.project.style.size_for_kind("groupLabel"), "all group labels",
                        commit, lambda v: ws.set_kind_size(v, "groupLabel"))
        self._show(ed, None)
        self.canvas.group_lanes = (first, last)   # (after the editor, which closed any other)
        ed.show_at(self._below(r))
        self.canvas.update()

    # ------------------------------------------------------------------------------------------------ Tab

    def next(self, back: bool = False) -> bool:
        """Tab: keeps what is typed in the open editor and opens the next one of its kind (back: the one before), round and round.
        False where there is no such thing, and Tab does what it always does."""
        place = self.place
        if self.open is None or place is None:
            return False
        ws = self.ws
        stops = self.stops(place)
        here = stops.index(place) if place in stops else None
        names, rows = len(ws.project.annotations), len(ws.project.rows)
        self.finish()
        if here is None:
            return True
        n = len(stops)
        order = [stops[(here + (n - k if back else k)) % n] for k in range(1, n + 1)]
        if place[0] == "name" and len(ws.project.annotations) < names:   # one without text went: the later ones moved up
            order = [("name", s[1] - (s[1] > place[1])) for s in order if s != place]
        if place[0] == "lane" and place[1] is None and len(ws.project.rows) > rows:   # its row has just been made
            r = next(i for i, row in enumerate(ws.project.rows) if row.type == "lanes")
            order = [("lane", r, s[2]) for s in order]
        left = self.stops(order[0]) if order else []
        for s in order:
            if s in left:
                self.open_place(s)
                break
        return True

    def stops(self, like: tuple) -> list:
        """Everything of like's kind that the canvas shows, in the order Tab goes through it."""
        ws = self.ws
        p, g = ws.project, ws.shown_stack
        if ws.shown_layout is None or g is None:
            return []
        if like[0] == "lane":   # left to right, the lanes without a label too
            return [("lane", like[1], i + 1) for i, x in enumerate(self.lane_columns()) if x is not None]
        if like[0] == "group":
            shown = self.lane_columns()
            groups = p.rows[like[1]].groups if 0 <= like[1] < len(p.rows) else []
            seen = [(q.lanes[0], j) for j, q in enumerate(groups) if 1 <= q.lanes[0] and q.lanes[1] <= len(shown)
                    and any(x is not None for x in shown[q.lanes[0] - 1:q.lanes[1]])]
            return [("group", like[1], j) for _first, j in sorted(seen)]
        if like[0] == "tick":   # one gel after the other, each from the top
            out = []
            for q in g.pieces:
                rows = [(g.figure_y(b.strip, b.y), i) for i, b in enumerate(p.ladder.bands if p.ladder else []) if b.strip == q.strip]
                out += [("tick", i) for y, i in sorted(r for r in rows if r[0] is not None)]
            return out
        rows = [(g.name_y(a.strip, a.y), i) for i, a in enumerate(p.annotations)]
        return [("name", i) for y, i in sorted(r for r in rows if r[0] is not None)]

    def lane_columns(self) -> list:
        return self.ws.lane_columns()

    def open_place(self, place: tuple) -> None:
        """Opens the editor of place as a click on it would, scrolled into view if it is out of sight."""
        ws, c = self.ws, self.canvas
        if place[0] == "tick":
            at = QPointF(c.mapFromGlobal(c.tick_anchor(place[1])[0]))
            c.reveal(QRectF(at.x() - 6, at.y() - 6, 12, 12))
            ws.selection = ("tick", place[1])
            self.tick(place[1])
            return
        if place[0] == "name":
            r = c.name_outline(place[1])
            if r is None:
                return
            c.reveal(r)
            ws.selection = ("name", place[1])
            self.name(place[1], self._below(c.name_outline(place[1])))
            return
        row = place[1]
        span = (place[2], place[2]) if place[0] == "lane" else tuple(ws.project.rows[row].groups[place[2]].lanes)
        group = place[2] if place[0] == "group" else None
        r = self.label_rect(row, span, group)
        if r is None:
            return
        c.reveal(r)
        at = self._below(self.label_rect(row, span, group))
        if row is None:
            self.lane_label(place[2], at)
            return
        role = Role("laneLabel" if group is None else "groupLabel", row, place[2])
        ws.selection = ("text", role)
        self.text(role, at)

    def _below(self, r: QRectF) -> QPoint:
        return self.canvas.mapToGlobal(QPoint(int(r.left()), int(r.bottom()) + 6))

    def label_rect(self, row: Optional[int], lanes: tuple, group: Optional[int] = None) -> Optional[QRectF]:
        """Where the label of a row over lanes (first, last) is, in view points, or would be while it has no text: over those lanes,
        level with the rest of its row. row None: a row that isn't there yet, right above the gel."""
        ws, c = self.ws, self.canvas
        l = ws.shown_layout
        if l is None:
            return None
        if row is not None:
            role = Role("laneLabel", row, lanes[0]) if group is None else Role("groupLabel", row, group)
            t = next((t for t in l.texts if t.role == role), None)
            if t is not None:
                return c.rect_view(t.bounds.x, t.bounds.y, t.bounds.w, t.bounds.h)
        columns = self.lane_columns()
        over = [x for x in columns[max(lanes[0], 1) - 1:lanes[1]] if x is not None]
        if not over:
            return None
        rows, style = ws.project.rows, ws.project.style

        def height(i: int) -> float:
            return 1.2 * style.size_for_kind("groupLabel" if 0 <= i < len(rows) and rows[i].type == "groups" else "laneLabel")

        def texts(i: int) -> list:
            return [t for t in l.texts if t.role.kind in ("laneLabel", "groupLabel", "rowName") and t.role.a == i]
        bottom = l.gel_rect.y - 2
        for i in range(row or 0):   # the rows below it: the top of what they have, or the line an empty one keeps
            bottom = min((t.bounds.y for t in texts(i)), default=bottom - height(i)) - style.row_gap_pt
        if row is not None and texts(row):
            bottom = max(t.bounds.y + t.bounds.h for t in texts(row))
        x, h = l.point((over[0] + over[-1]) / 2, 0)[0], height(row or 0)
        return c.rect_view(x - h / 2, bottom - h, h, h)


