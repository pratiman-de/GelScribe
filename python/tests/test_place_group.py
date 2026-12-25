"""A group label put over lanes, and the row it goes to (the Mac's PlaceGroupTests)."""
from gelscribe.core import labels as ql
from gelscribe.core import ops
from gelscribe.core.model import GelProject, LabelRow, LaneDivider


def gel(quick=""):
    p = GelProject(image="gel.png")
    p.lanes.dividers = [LaneDivider(x_top=i * 20, x_bottom=i * 20, dot_y=10) for i in range(1, 9)]
    p.lanes.outer_lanes = True
    if quick:
        ops.apply_quick_labels(p, quick)
    return p


def spans(p):
    return [["lanes"] if r.type == "lanes" else [f"{g.text} {g.first}-{g.last}" for g in r.groups] for r in p.rows]


LANES = "|L|P|L|P|L|P|L|P"


def test_groups_of_one_kind_share_a_row():
    p = gel()
    ops.place_group(p, "0", 2, 3)
    ops.place_group(p, "50", 4, 5)
    assert spans(p) == [["0 2-3", "50 4-5"]]


def test_a_wider_group_goes_over_and_a_narrower_one_under():
    p = gel(LANES)
    ops.place_group(p, "0", 2, 3)
    ops.place_group(p, "WT", 2, 5)
    assert spans(p) == [["lanes"], ["0 2-3"], ["WT 2-5"]]
    # each finds the row of its own kind, whichever comes first
    for text, a, b in (("KO", 6, 9), ("50", 4, 5), ("0", 6, 7)):
        ops.place_group(p, text, a, b)
    assert spans(p) == [["lanes"], ["0 2-3", "50 4-5", "0 6-7"], ["WT 2-5", "KO 6-9"]]

    q = gel(LANES)   # the wide ones first
    ops.place_group(q, "WT", 2, 5)
    q.style.text_sizes = {"group.1.0": 9, "lane.0.3": 6, "rowname.1": 8, "title": 10}
    assert ops.place_group(q, "0", 2, 3) == (1, 0)
    assert spans(q) == [["lanes"], ["0 2-3"], ["WT 2-5"]]
    assert q.style.text_sizes == {"group.2.0": 9, "lane.0.3": 6, "rowname.2": 8, "title": 10}


def test_the_same_lanes_again_and_lanes_half_taken_get_a_row_above():
    p = gel()
    for text, a, b in (("a", 2, 4), ("b", 2, 4), ("c", 4, 6)):
        ops.place_group(p, text, a, b)
    assert spans(p) == [["a 2-4"], ["b 2-4"], ["c 4-6"]]


def test_an_empty_group_row_is_used_first():
    p = gel(LANES)
    ops.place_group(p, "0", 2, 3)
    p.rows.append(LabelRow(type="groups", name="Strain"))
    ops.place_group(p, "WT", 4, 5)
    assert spans(p) == [["lanes"], ["0 2-3"], ["WT 4-5"]]


def test_quick_labels_says_the_same():
    p = gel(LANES)
    for text, a, b in (("WT", 2, 5), ("KO", 6, 9), ("50", 4, 5), ("0", 2, 3), ("0", 6, 7), ("50", 8, 9)):
        ops.place_group(p, text, a, b)
    assert ql.shorthand(p) == "|WT{0{L|P}|50{L|P}}|KO{0{L|P}|50{L|P}}"
