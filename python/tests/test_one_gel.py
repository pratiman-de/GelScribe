"""One gel of a figure on its own (its project, its picture and labels, the export note, `render --gel`), and the check for lane labels
drawn over each other. The same cases as the Mac tests."""
import io

import numpy as np
import pytest
from PIL import Image

from gelscribe.core import ops
from gelscribe.core.image import SourceImage, WorkingImage
from gelscribe.core.layout import lane_label_overlap, layout
from gelscribe.core.model import BandAnnotation, GelProject, LabelGroup, LabelRow, PixelRect
from gelscribe.core.one_gel import one_gel_package
from gelscribe.core.package import GelPackage
from gelscribe.core.strips import StackedFigure, strip_images
from kit import Bench, color_png, gel_png, scan16

RED = scan16(lambda x, y: 6 + (x * 191 + y * 97) % 23400)
GREEN = scan16(lambda x, y: 4 + (x * 13 + y * 7) % 365)
W, H = 120, 80


def stacked(pkg) -> StackedFigure:
    return StackedFigure(pkg.project, WorkingImage(SourceImage(pkg.image_data), pkg.project), strip_images(pkg))


def texts(lay) -> dict:
    """Where each text's middle is, in gel pixels across."""
    out = {}
    for t in lay.texts:
        b = t.bounds
        out[t.string] = lay.pixel((b.min_x + b.max_x) / 2, (b.min_y + b.max_y) / 2)[0]
    return out


@pytest.fixture
def pkg() -> GelPackage:
    """A.png (the lanes) over B.png, which is lined up 3 px to the right and stretched a little and has a tick and a name of its own;
    two names on gel 1, the second with a size of its own."""
    pkg = GelPackage.create(RED, "A.png")
    p = pkg.project
    p.strict, p.fill_mode = False, "white"
    ops.set_dividers(p, [24, 44, 64, 84], W, H)
    p.crop = PixelRect(4, 6, 110, 74)
    ops.set_rotation(p, 1.5, W, H)
    ops.add_tick(p, 20, 250, lane=1, gel_center_x=60)
    ops.add_tick(p, 50, 100, lane=1, gel_center_x=60)
    ops.add_annotation(p, "Band 1", 40)
    pkg.add_strip(GREEN, "B.png")
    p.title = "Blot 1"
    ops.apply_quick_labels(p, "L|W|1|2|3")
    s = p.strips[0]
    s.strict, s.shift, s.scale, s.top, s.bottom = False, 3, 1.02, 10, 70
    ops.add_tick(p, 30, 250, lane=1, gel_center_x=60, strip=1)
    ops.add_annotation(p, "Band 2", 60)
    p.style.text_sizes["name.1"] = 9
    p.annotations.append(BandAnnotation(40, "Own", strip=1))
    return pkg


def test_a_stacked_gel_is_a_one_gel_project_of_its_own(pkg):
    one, p = one_gel_package(pkg, 1, "Blot 1 - Gel 2"), pkg.project
    q = one.project
    assert q.image == "B.png" and one.image_data == pkg.strip_data(1) and q.image_sha256 == p.strips[0].image_sha256 and q.strips == []
    assert q.figure_name == "Blot 1 - Gel 2" and q.title == "Blot 1" and q.rows == p.rows and q.strict == p.is_strict(1)
    # its kept rectangle as the crop, the lanes where the alignment puts them on it
    left, right = p.kept_columns(1, W, W, H)
    assert q.crop == PixelRect(left, 10, right, 70)
    assert q.lanes.centers == [1.02 * c + 3 for c in p.lanes.centers] and len(q.lanes.dividers) == 4
    # only its own marks, as the gel with the lanes' now; a name's own size stays with it
    assert [(b.y, b.strip) for b in q.ladder.bands] == [(30, None)]
    assert [a.text for a in q.annotations] == ["Own"] and "name.0" not in q.style.text_sizes
    lanes = one_gel_package(pkg, None).project
    assert lanes.image == "A.png" and [a.text for a in lanes.annotations] == ["Band 1", "Band 2"]
    assert lanes.style.text_sizes["name.1"] == 9 and len(lanes.ladder.bands) == 2
    assert GelProject.loads(q.dumps()) == q


def test_a_gel_alone_exports_as_its_view_shows_it(pkg):
    fig = stacked(pkg)
    alone, piece = fig.alone(1), fig.stack.piece(1)
    assert alone.is_alone and alone.alone_gel == 1 and [q.strip for q in alone.stack.pieces] == [1]
    assert (alone.layout.crop.y0, alone.layout.crop.y1) == (piece.top, piece.bottom)   # its rows, where they are in the figure
    strings = {t.string for t in alone.layout.texts}
    assert strings >= {"Blot 1", "L", "W", "1", "2", "3", "250", "kDa", "Own"} and "Band 1" not in strings
    a, b = (Image.open(io.BytesIO(f.export("png"))) for f in (alone, fig))
    assert a.height < b.height
    assert alone.export("pdf").startswith(b"%PDF") and b"<svg" in alone.export("svg") and alone.export("tiff")[:2] in (b"II", b"MM")
    note, whole = alone.info().description, fig.info().description   # that gel only, and where it sits
    assert f"Source B.png sha256 {pkg.project.strips[0].image_sha256}" in note and "A.png" not in note
    assert "Gel 2 of a figure of 2 gels, exported on its own." in note and "Stretched (scaled 1.0200×), as in the figure." in note
    assert "A.png" in whole and "B.png" in whole
    lanes = fig.alone(None)   # the gel with the lanes alone is drawn as its own view always was
    assert lanes.layout.size == layout(pkg.project, W, H).size
    assert "Gel 1 of a figure of 2 gels, exported on its own." in lanes.info().description
    assert fig.alone(2) is None


def test_a_gel_that_keeps_its_pixels_exports_them_untouched(pkg):
    pkg.project.strips[0].strict = True   # a whole-pixel shift, no stretch: its own 16-bit values
    gel = stacked(pkg).alone(1).gel
    assert gel.dtype == np.uint16 and gel.shape[0] == 60
    # the lanes gel keeping its pixels in another format doesn't matter to gel 2 alone (a colour gel 3 does to the figure)
    pkg.add_strip(color_png(), "D.png")
    pkg.project.strips[1].strict = True
    mixed = stacked(pkg)
    assert mixed.strict_problem and mixed.alone(1).strict_problem is None and mixed.alone(1).gel is not None


@pytest.mark.parametrize("main_position", [0, 1])
def test_a_gel_alone_has_the_labels_it_has_in_the_figure(main_position):
    """Two gels side by side, three lanes each, a row of labels across both and a group over lanes 3 and 4 (one on each)."""
    pkg = GelPackage.create(RED, "A.png")
    pkg.add_strip(GREEN, "B.png")
    p = pkg.project
    ops.set_arrangement(p, "side_by_side")
    for g in (None, 1):
        ops.set_dividers(p, [40, 80], W, H, g)
    p.main_position, p.title = main_position, None
    p.rows = [LabelRow(type="lanes", labels=list("abcdef")),
              LabelRow(type="groups", groups=[LabelGroup("both", [3, 4]), LabelGroup("left", [1, 2])])]
    fig = stacked(pkg)
    whole = texts(fig.layout)
    assert "both" in whole
    for g in (None, 1):
        first = p.position_of(g) == 0
        alone, piece = fig.alone(g), fig.stack.piece(g)
        t = texts(alone.layout)
        assert set(t) == ({"a", "b", "c", "left", "both"} if first else {"d", "e", "f", "both"})
        for label in "abc" if first else "def":   # each over the lane it is over in the figure
            assert abs((t[label] - alone.layout.crop.x0) - (whole[label] - piece.left)) < 1e-6
        assert abs(t["both"] - t["c" if first else "d"]) < 1e-6   # over the one lane of it that shows


def test_a_group_stays_over_the_lanes_of_it_that_show():
    p = GelPackage.create(RED, "A.png").project
    ops.set_dividers(p, [24, 48, 72, 96], W, H)   # centres 12, 36, 60, 84, 108
    p.rows = [LabelRow(type="groups", groups=[LabelGroup("g", [2, 5]), LabelGroup("h", [1, 1])])]
    p.crop = PixelRect(20, 0, 100, 80)
    lay = layout(p, W, H)
    t = texts(lay)
    assert "h" not in t and abs(t["g"] - 60) < 1e-6   # lanes 2 to 4 show
    assert len(lay.lines) == 1   # its underline, over the same lanes
    a, b = (lay.pixel(*q)[0] for q in lay.lines[0].points)
    assert abs((a + b) / 2 - 60) < 1e-6
    p.rows[0].groups = [LabelGroup("g", [2, 6])]   # a lane that doesn't exist (fewer dividers now): not drawn
    assert "g" not in texts(layout(p, W, H))


def test_render_gel_renders_that_gel_alone(tmp_path):
    b = Bench(tmp_path)
    c = [60 + 70 * i for i in range(5)]
    b.file("A.png").write_bytes(gel_png(420, 160, c, [60, 110]))
    b.file("B.png").write_bytes(gel_png(420, 120, c, [50]))
    b.ok("new", "A.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--title", "Blot 1", "--add-gel", "B.png")
    b.ok("render", "P.gelscribe", "--formats", "png,pdf")
    b.ok("render", "P.gelscribe", "--gel", 2, "--formats", "png,pdf")
    assert b.file("P - Gel 2.pdf").exists()
    assert Image.open(b.file("P - Gel 2.png")).height < Image.open(b.file("P.figure.png")).height
    b.ok("render", "P.gelscribe", "--gel", 1, "-o", "one", "--formats", "png")
    assert b.file("one.png").exists()
    r = b.run("render", "P.gelscribe", "--gel", 3)
    assert r.status == 1 and r.err == "gelscribe: there's no gel 3: the figure has 2\n"


# ---------------------------------------------------------------------------------------------------- labels over each other


def overlap(labels, angle=0):
    """Ten lanes 40 pixels apart with these labels."""
    p = GelProject(image="gel.png")
    p.lanes.centers, p.lanes.width = [20 + 40 * i for i in range(10)], 40
    p.rows = [LabelRow(type="lanes", labels=list(labels), rotation=angle)]
    return lane_label_overlap(p, layout(p, 400, 200), 400, 200)


def test_overlap_follows_the_angle():
    long = [f"Sample {i} mut" for i in range(1, 11)]
    assert overlap(long) == "turn" and overlap(long, 45) is None and overlap(long, 90) is None
    assert overlap("ABC") is None and overlap([]) is None


def test_a_minus_under_a_long_neighbour_counts():   # it is thinner than half a point
    assert overlap(["a very long label", "−", "+"]) is not None and overlap("−+−+") is None
