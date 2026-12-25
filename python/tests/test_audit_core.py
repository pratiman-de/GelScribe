"""What the audit before 1.0.0 found in the core: the wedges an earlier rotation left, lanes that lean, control characters, overlays of
scans with dark bands, resized gels beside kept ones, orientation tags, label schemes. The same cases as the Mac's AuditKitTests; what
it says of measuring and Find Ladder is in test_measure_v2.py and test_ladder_pattern.py. Every image is made here."""
import io
import json
import math
from xml.etree import ElementTree

import numpy as np
import pytest
from PIL import Image

from gelscribe.core import detect, ladders, layout, ops, overlay, render
from gelscribe.core.edit_notes import carried_note, checked_crop
from gelscribe.core.image import ImageError, SourceImage, WorkingImage, padding_mask, rotated
from gelscribe.core.model import (BandAnnotation, ChannelLevels, GelProject, GelStrip, LabelGroup, LabelRow, Ladder, LadderBand,
                                  LaneDivider, Lanes, PixelRect)
from gelscribe.core.package import GelPackage, ProjectError, opening_notes
from gelscribe.core.scheme import LabelScheme
from gelscribe.core.strips import StackedFigure, strip_images
from kit import gel_png, png, put, tiff


def gray(w, h, value) -> np.ndarray:
    """An 8-bit gray image of value(x, y), as a WorkingImage has it (0 to 1)."""
    yy, xx = np.mgrid[0:h, 0:w].astype(float)
    return (np.floor(np.clip(value(xx, yy), 0, 255) + 0.5) / 255).astype(np.float32)


def noise(x, y) -> np.ndarray:
    """Repeatable noise, about -1 to 1."""
    return np.random.default_rng(11).uniform(-1, 1, x.shape)


def eight(a) -> np.ndarray:
    return np.floor(a * 255 + 0.5).astype(np.uint8)


def six_bands(w=600, h=400) -> np.ndarray:
    """Six lanes of one band each on light gray with noise."""
    return gray(w, h, lambda x, y: 205 + 8 * noise(x, y) - 150 * np.exp(-(x % 100 - 50) ** 2 / 500 - (y - 200) ** 2 / 60))


def turned(degrees, fill, w=600) -> np.ndarray:
    """six_bands rotated and stored in 8 bits, as a program that turned it before would have."""
    return (eight(rotated(six_bands(w), degrees, fill / 255)) / 255).astype(np.float32)


# ---------------------------------------------------------------------------------------------------- wedges


@pytest.mark.parametrize("fill", [255, 128, 0])
def test_wedges_of_an_earlier_rotation_are_still_found(fill):
    for degrees in (0.5, -1, 2, -3, 5, -10, 15, -20):
        w = 1600 if abs(degrees) < 1 else 600
        g = turned(degrees, fill, w)
        if np.bincount(eight(g).ravel(), minlength=256).argmax() == fill:
            continue   # the picture's commonest value is taken for its background
        mask, t = padding_mask(g), math.radians(abs(degrees))

        def big(half) -> bool:   # one under 500 px is too small to count
            return half * half * math.tan(t) / 2 * (1 - math.tan(t / 2)) ** 2 > 600
        along, down = [mask[0, 0], mask[-1, -1]], [mask[0, -1], mask[-1, 0]]
        if degrees < 0:
            along, down = down, along
        assert all(along) or not big(w / 2), degrees
        assert all(down) or not big(200), degrees
        assert not mask[200, w // 2]


@pytest.mark.parametrize("fill", [255, 128, 0])
def test_wedges_cropped_after_rotating_are_still_found(fill):
    g = turned(6, fill)
    for x0, y0, x1, y1 in ((0, 0, 200, 400), (0, 0, 600, 200), (20, 10, 600, 400), (0, 0, 130, 390), (300, 0, 600, 390)):
        cut = g[y0:y1, x0:x1]
        assert padding_mask(cut).sum() >= 0.8 * (np.abs(cut * 255 - fill) < 1).sum(), (x0, y0, x1, y1)


def test_a_wedge_in_a_jpeg_is_still_found():
    out = io.BytesIO()
    Image.fromarray(eight(turned(4, 255))).save(out, "JPEG", quality=90)
    mask = padding_mask(SourceImage(out.getvalue()).gray)
    assert mask[0, 0] and mask[-1, -1]


@pytest.mark.parametrize("inverted", [False, True])
def test_a_saturated_band_at_a_corner_is_never_painted(inverted):
    """An oval, one with soft edges cut flat by saturation, a flat bar, a square, and light ones on dark."""
    def painted(value) -> int:
        return int(padding_mask(gray(400, 300, lambda x, y: 255 - value(x, y) if inverted else value(x, y))).sum())
    for rx, ry in ((30, 25), (60, 20), (150, 12), (200, 7), (300, 5), (25, 90), (100, 60)):
        def off(x, y):
            return (x / rx) ** 2 + ((299 - y) / ry) ** 2
        assert painted(lambda x, y: np.where(off(x, y) < 1, 0, 205 + 6 * noise(x, y))) == 0, (rx, ry)
        assert painted(lambda x, y: 205 - 500 * np.exp(-off(x, y)) + 6 * noise(x, y)) == 0, (rx, ry)
    assert painted(lambda x, y: np.where(y >= 280, 0, 205 + 6 * noise(x, y))) == 0
    assert painted(lambda x, y: np.where((x < 40) & (y >= 270), 0, 205 + 6 * noise(x, y))) == 0


def test_a_corner_of_uneven_background_clipped_to_white_is_never_painted():
    assert not padding_mask(gray(500, 400, lambda x, y: 300 - 0.22 * np.hypot(x, y) + 3 * noise(x, y))).any()
    assert not padding_mask(gray(500, 400, lambda x, y: 290 - 0.12 * x - 0.2 * y)).any()   # a straight edge, but no step


@pytest.mark.parametrize("dark", [False, True])
def test_the_empty_bed_around_a_membrane_is_shown_but_not_taken_for_gel(dark):
    """The bed is part of the scan, so it is never painted, but detection and the Auto range work from the membrane alone."""
    def v(x, y):   # bright bands on a membrane at about 100, the bed at 0; or all of it the other way round
        edge = 90 + 12 * np.sin(y / 23) + 5 * np.sin(y / 7)
        a = 100 + 0.6 * noise(x, y) + 90 * np.exp(-((x - 100) % 70 - 35) ** 2 / 300 - (y - 200) ** 2 / 40)
        a[(x < edge) | (x > 500 + edge / 2) | (y < 60 + 9 * np.sin(x / 31))] = 0
        return 255 - a if dark else a
    source = SourceImage(png(eight(gray(600, 400, v))))
    w = WorkingImage(source, GelProject(image="", strict=False))
    assert not padding_mask(source.gray).any() and w.picture[3, 3] == source.gray[3, 3]
    low, high = w.gel_stats(PixelRect(0, 0, 600, 400)).auto
    assert high < 165 / 255 if dark else low > 90 / 255
    assert abs(w.background * 255 - (155 if dark else 100)) < 2
    signal = w.darkness(dark)
    assert signal[3, 3] == 0 and signal[200, 597] == 0
    # with the bands on the bed's side of the background it may be a saturated band, so it stays visible
    assert w.darkness(not dark)[3, 3] > 50


# ---------------------------------------------------------------------------------------------------- lanes that lean


def test_finding_and_snapping_follow_a_leaning_lane():
    """Six lanes 40 px apart, leaning 40 px over 400 rows, a band in each at a height that tells the lanes apart."""
    def v(x, y):
        a = np.full(x.shape, 220.0)
        for i in range(6):
            a[(np.abs(x - 60 - 40 * i - y / 10) < 13) & (np.abs(y - 320 - 6 * i) < 4)] = 40
        return a
    p = GelProject(image="a.png")
    p.lanes = Lanes(dividers=[LaneDivider(40 + 40 * i, 80 + 40 * i, 30) for i in range(7)], outer_lanes=False)
    p.sync_lane_centers(420, 400)
    dark = WorkingImage(SourceImage(png(eight(gray(420, 400, v)))), p).darkness(True)
    for i in range(6):
        row = 320 + 6 * i
        line = ops.lane_line(p, None, i + 1, 420, 400)
        assert abs(line.x_at(row) - (60 + 40 * i + row / 10)) < 0.5
        assert abs(detect.snap_band(dark, line.x_at(row), row + 5, line.width) - row) <= 1
        x, _ = ops.lane_columns_at(p, None, 60 + 40 * i + row / 10, row, 420, 400)
        assert abs(x - line.x_at(row)) < 1e-6
    r = ops.find_ladder_bands(p, dark, None, 3, [100], (0, 400), 210)
    assert r.found == 1 and abs(p.ladder.bands[0].y - 332) <= 1


# ---------------------------------------------------------------------------------------------------- text and the file


def test_a_null_in_any_text_opens_again_and_is_gone(tmp_path):
    pkg = GelPackage.create(gel_png(100, 80), "a.png")
    p = pkg.project
    p.title = "a\0b"
    p.rows = [LabelRow(type="lanes", name="r\x01", labels=["one\x0btwo", "x\u2028y", "tab\there\nline"]),
              LabelRow(type="groups", groups=[LabelGroup("g\0", [1])])]
    p.annotations = [BandAnnotation(10, "n\0ame")]
    p.style.font, p.figure_name = "Ari\0al", "f\0"
    p.ladder = Ladder(name="l\0", unit="k\0Da", bands=[])
    pkg.write(tmp_path / "P.gelscribe")
    q = GelPackage.read(tmp_path / "P.gelscribe").project
    assert q.title == "ab" and q.rows[0].name == "r" and q.rows[0].labels == ["one\ntwo", "x\ny", "tab\there\nline"]
    assert q.rows[1].groups[0].text == "g" and q.annotations[0].text == "name" and q.style.font == "Arial"
    assert q.ladder.unit == "kDa" and q.ladder.name == "l" and q.figure_name == "f"


def test_an_svg_with_control_characters_is_well_formed():
    p = GelProject(image="a.png", title="t\x01\uffff<b>")
    p.lanes = Lanes(centers=[50], width=40)
    p.rows = [LabelRow(type="lanes", labels=["a\x0bb\0"])]
    out = render.svg(layout.layout(p, 100, 80), None, render.ExportInfo("t\x01", "d\x0b"))
    ElementTree.fromstring(out)
    assert "&lt;b&gt;" in out


def test_unknown_keys_survive_and_the_others_add_nothing():
    pkg = GelPackage.create(gel_png(100, 80), "a.png")
    pkg.add_strip(gel_png(100, 80, noise=1), "b.png")
    plain = pkg.project.dumps()
    assert GelProject.loads(plain).dumps() == plain
    d = json.loads(plain)
    d["later"] = {"list": [1, 2.5, "x", None, True], "n": 7}
    d["strips"][0]["later_too"] = "kept"
    out = GelProject.from_json(d).dumps()
    assert json.loads(out) == d and GelProject.loads(out).dumps() == out


@pytest.mark.parametrize("name", ["project.json", "figures.json", "Figure-2.json"])
def test_a_reserved_image_name_is_refused(tmp_path, name):
    folder = put({"project.json": json.dumps({"image": name}).encode()}, tmp_path / "P.gelscribe")
    with pytest.raises(ProjectError):
        GelPackage.read(folder)


# ---------------------------------------------------------------------------------------------------- overlays


@pytest.mark.parametrize("red_dark, green_dark", [(True, True), (True, False), (False, True), (False, False)])
def test_bands_are_bright_in_their_colour_whichever_way_the_scans_are(tmp_path, red_dark, green_dark):
    """Lane 1 has a band in both scans, lane 2 only in the red one, lane 3 only in the green one."""
    def scan(dark, lanes) -> bytes:
        def v(x, y):
            band = np.isin(x // 100, lanes) & (np.abs(x % 100 - 50) < 25) & (np.abs(y - 50) < 8)
            return np.where(band, 20, 250) if dark else np.where(band, 235, 5)
        return png(eight(gray(300, 100, v)))
    pkg = GelPackage.create(scan(red_dark, [0, 1]), "M_a.png")
    pkg.add_strip(scan(green_dark, [0, 2]), "M_b.png")
    k = pkg.add_overlay(None, 1)
    p = pkg.project
    src = SourceImage(pkg.strip_data(k))
    shown = np.asarray(WorkingImage(src, p.strip_project(k)).figure_image(p.strip_project(k)))
    if shown.dtype == np.uint16:
        shown = shown >> 8
    both, red, green, none = (shown[y, x].astype(int) for x, y in ((50, 50), (150, 50), (250, 50), (100, 10)))
    assert both[0] > 200 and both[1] > 200 and both[2] == 0
    assert red[0] > 200 and red[1] < 40 and red[2] == 0
    assert green[0] < 40 and green[1] > 200 and green[2] == 0
    assert none.max() < 40
    assert (overlay.note(p, k) is not None) == (red_dark or green_dark)
    # the file keeps the levels, and the setting comes back from the project file
    assert src.pixels[50, 150, 0] == (20 if red_dark else 235) * 257
    pkg.write(tmp_path / "P.gelscribe")
    back = GelPackage.read(tmp_path / "P.gelscribe").project
    assert back == p and back.strips[1].display.channels.red.invert is red_dark


def test_an_older_overlay_is_read_without_inversion():
    l = ChannelLevels.from_json({"black": 0, "white": 1})
    assert not l.invert and "invert" not in l.to_json()


# ---------------------------------------------------------------------------------------------------- geometry


@pytest.mark.parametrize("scale", [1.37, 0.83, 1.5, 1])
def test_a_kept_gel_beside_a_resized_one_keeps_every_pixel(scale):
    kept = eight(gray(151, 120, lambda x, y: (x * 37 + y * 91) % 256))
    pkg = GelPackage.create(png(eight(six_bands(200, 120))), "a.png")
    pkg.add_strip(png(eight(six_bands(211, 140))), "b.png")
    pkg.add_strip(png(kept), "c.png")
    p = pkg.project
    p.strict = False
    ops.set_arrangement(p, "side_by_side")
    p.strips[0].strict, p.strips[0].scale, p.strips[1].strict = False, scale, True

    def figure(q):
        return StackedFigure(q, WorkingImage(SourceImage(pkg.image_data), q), strip_images(GelPackage(q, pkg.image_data, pkg.strip_images)))
    fig = figure(p)
    piece, img = fig.stack.pieces[2], fig.gel
    x0, y0 = int(piece.left), int(piece.top - fig.stack.crop.y0)
    part = img[y0:y0 + 120, x0:x0 + 151]
    assert piece.left == x0 and np.array_equal(part if part.ndim == 2 else part[..., 0], kept)
    q = p.copy()   # without a kept gel after it, the resized gel keeps its exact width
    q.strips[1].strict = False
    free = figure(q).stack.pieces[1]
    assert abs(free.right - free.left - 211 / scale) < 1e-9


@pytest.mark.parametrize("k", [None, 1])
def test_centres_without_dividers_are_mirrored_with_the_gel(k):
    p = GelProject(image="a.png", strips=[GelStrip("b.png")])
    p.arrangement = "side_by_side"
    p.lanes, p.strips[0].lanes = Lanes(centers=[60, 120, 180], width=40), Lanes(centers=[60, 120, 180], width=40)
    ops.flip(p, k, True, 400, 200)
    assert p.lanes_of(k).centers == [219, 279, 339]
    ops.flip(p, k, False, 400, 200)
    assert p.lanes_of(k).centers == [219, 279, 339]
    ops.turn(p, k, 2, 400, 200)
    assert p.lanes_of(k).centers == [60, 120, 180]


@pytest.mark.parametrize("tag", range(1, 9))
def test_an_orientation_tag_is_followed(tag):
    """Each tag's file opens looking as any viewer shows it."""
    a = eight(gray(64, 48, lambda x, y: np.where(x < 20, np.where(y < 12, 0, 90), 220)))
    exif, out = Image.Exif(), io.BytesIO()
    exif[274] = tag
    Image.fromarray(a).save(out, "TIFF", exif=exif)
    data = out.getvalue()
    p = GelPackage.create(data, "a.tif").project
    assert (tag == 1) == (p.turn == 0 and p.flip == "none") and len(opening_notes(data)) == (0 if tag == 1 else 1)
    want = {1: a, 2: a[:, ::-1], 3: a[::-1, ::-1], 4: a[::-1], 5: a.T, 6: np.rot90(a, -1), 7: a[::-1, ::-1].T, 8: np.rot90(a)}[tag]
    assert np.array_equal(eight(WorkingImage(SourceImage(data), p).source.gray), want)
    other = GelPackage.create(gel_png(100, 80), "m.png")
    other.add_strip(data, "a.tif")
    assert (other.project.strips[0].turn, other.project.strips[0].flip) == (p.turn, p.flip)


def test_pages_huge_images_and_crops_are_said():
    pages = tiff(np.stack([eight(six_bands(100, 80))] * 3), photometric="minisblack")
    assert "3 images" in opening_notes(pages)[0] and opening_notes(gel_png(100, 80)) == []
    out = io.BytesIO()
    Image.new("1", (20000, 13000), 1).save(out, "PNG")
    with pytest.raises(ImageError, match="250 megapixels"):
        SourceImage(out.getvalue())
    assert checked_crop(PixelRect(500, 500, 900, 900), 300, 200)[0] is None
    part, said = checked_crop(PixelRect(100, 50, 900, 150), 300, 200)
    assert part == PixelRect(100, 50, 300, 150) and said
    assert checked_crop(PixelRect(0, 0, 300, 200), 300, 200)[1] is None


def test_names_carried_by_a_scheme_stay_inside_and_are_counted():
    p = GelProject(image="a.png")
    p.annotations = [BandAnnotation(250, "A"), BandAnnotation(40, "B", y2=300, marker="bracket")]
    p.lanes = Lanes(centers=[50], width=40)
    q = GelProject(image="b.png")
    assert LabelScheme.of(p, False).apply(q, 300, 200) == 2
    assert [a.y for a in q.annotations] == [200, 40] and q.annotations[1].y2 == 200
    assert LabelScheme.of(p, True).apply(q, 300, 400) == 0
    assert carried_note(0) is None and carried_note(2).startswith("2 band names")


def test_another_ladder_leaves_no_old_size_on_a_hidden_tick():
    a = ladders.all_presets()[0]
    b = next(x for x in ladders.all_presets() if x.unit != a.unit)
    p = GelProject(image="a.png", crop=PixelRect(0, 0, 100, 100))
    p.ladder = Ladder(name=a.display_name, unit=a.unit, sizes=list(a.sizes), bands=[LadderBand(50, 100), LadderBand(180, 25)])
    same = p.copy()
    ops.apply_preset(same, a)
    assert same.ladder.bands[1].size == 25
    ops.apply_preset(p, b)
    assert p.ladder.bands[1].size is None and p.ladder.bands[0].size == b.sizes[0]
