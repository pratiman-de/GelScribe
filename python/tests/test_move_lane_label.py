"""Lane labels list: drag a label to another lane, or Move Up / Move Down."""
import sys
from pathlib import Path

from PySide6.QtCore import QMimeData, QPointF, Qt
from PySide6.QtGui import QDropEvent

sys.path.insert(0, str(Path(__file__).parent))
from test_app import app, close, gel, place_lanes, settle, show, win   # noqa: E402,F401 (fixtures)

from gelscribe.core import ops   # noqa: E402
from gelscribe.core.model import GelProject, LabelGroup, LabelRow   # noqa: E402


def project():
    p = GelProject(image="x.png")
    p.lanes.centers = [10, 20, 30, 40, 50]
    p.rows = [LabelRow("lanes", labels=["Ladder", "A", "B", "C"]),   # one short: lane 5 has no label yet
              LabelRow("groups", groups=[LabelGroup("WT", [2, 3])])]
    p.style.text_sizes = {"lane.0.2": 9, "lane.0.4": 6, "group.1.0": 11}
    return p


def test_moves_down_and_up_like_a_list():
    p = project()
    assert ops.move_lane_label(p, 2, 4)
    assert p.rows[0].labels == ["Ladder", "B", "C", "A", ""]
    assert p.style.text_sizes == {"lane.0.4": 9, "lane.0.3": 6, "group.1.0": 11}   # sizes go with their labels
    assert ops.move_lane_label(p, 4, 2)
    assert p.rows[0].labels == ["Ladder", "A", "B", "C", ""]
    assert p.style.text_sizes == project().style.text_sizes


def test_lanes_and_groups_stay():
    p = project()
    ops.move_lane_label(p, 5, 1)
    assert p.rows[0].labels == ["", "Ladder", "A", "B", "C"]
    assert p.lanes.centers == [10, 20, 30, 40, 50]
    assert p.rows[1] == project().rows[1]


def test_refuses_nonsense():
    p = project()
    for f, t in [(2, 2), (0, 2), (2, 6), (6, 1)]:
        assert not ops.move_lane_label(p, f, t)
    assert p == project()
    assert not ops.move_lane_label(GelProject(image="x.png"), 1, 2)


def test_drop_on_a_row_in_the_list(win):
    from gelscribe.app.inspector import LANE_MIME, LaneLabelRow
    n = place_lanes(win)
    win.ws.set_lane_label(1, "Ladder")
    win.ws.set_lane_label(2, "A")
    win.ws.set_lane_label(3, "B")
    settle()
    rows = {r.lane: r for r in win.inspector.findChildren(LaneLabelRow)}
    assert len(rows) == n
    md = QMimeData()
    md.setData(LANE_MIME, f"{id(win.ws)}:2".encode())
    ev = QDropEvent(QPointF(5, 5), Qt.DropAction.MoveAction, md, Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier)
    rows[3].dropEvent(ev)
    settle()
    labels = next(r.labels for r in win.ws.project.rows if r.type == "lanes")
    assert labels[:3] == ["Ladder", "B", "A"]
    win.ws.undo.undo()
    labels = next(r.labels for r in win.ws.project.rows if r.type == "lanes")
    assert labels[:3] == ["Ladder", "A", "B"]
    md.setData(LANE_MIME, b"12345:2")   # another window's list: ignored
    rows = {r.lane: r for r in win.inspector.findChildren(LaneLabelRow)}
    rows[3].dropEvent(QDropEvent(QPointF(5, 5), Qt.DropAction.MoveAction, md, Qt.MouseButton.LeftButton,
                                 Qt.KeyboardModifier.NoModifier))
    settle()
    assert next(r.labels for r in win.ws.project.rows if r.type == "lanes")[:3] == ["Ladder", "A", "B"]
