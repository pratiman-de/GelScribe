"""Two gray scans of one membrane (a 700 and an 800 channel) made into a colour overlay gel, and colour gels with a display range
for each channel. The same cases as the Mac tests (OverlayTests.swift); every image here is made in code."""
import copy
import hashlib
import io
import json
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from gelscribe import cli
from gelscribe.core import ops, overlay, render
from gelscribe.core import strips as stacked
from gelscribe.core.image import ImageError, SourceImage, WorkingImage, channel_tables, lookup_table, render_gray
from gelscribe.core.model import ChannelLevels, DisplayChannels, DisplaySettings, GelProject, OverlaySource
from gelscribe.core.overlay import OverlayError
from gelscribe.core.package import GelPackage


def png(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.save(buf, "PNG")
    return buf.getvalue()


def gray_scan(width: int, height: int, value, eight: bool = False) -> bytes:
    """A gray PNG (16-bit, or 8-bit with eight) of value(x, y)."""
    yy, xx = np.mgrid[0:height, 0:width]
    v = np.vectorize(value)(xx, yy)
    return png(Image.fromarray(v.astype(np.uint8 if eight else np.uint16)))


def color_scan(width: int, height: int) -> bytes:
    """An 8-bit RGB PNG, every pixel the same colour."""
    return png(Image.new("RGB", (width, height), (204, 77, 26)))


def scan700(w: int = 120, h: int = 80) -> bytes:
    """The 700 channel: bright (up to about 23000) with texture. The texture term keeps any region from being flat: the Mac and
    Python versions turn a colour image into gray their own ways, and a smooth one can have a flat corner wedge in one only."""
    return gray_scan(w, h, lambda x, y: 6 + (x * 191 + y * 97 + (x * x * 7 + y * y * 13 + x * y * 31) % 9000) % 23400)


def scan800(w: int = 120, h: int = 80) -> bytes:
    """The 800 channel: faint (a few hundred)."""
    return gray_scan(w, h, lambda x, y: 4 + (x * 13 + y * 7 + (x * x * 3 + y * y * 5 + x * y * 11) % 200) % 365)


def pair() -> GelPackage:
    """A project with S_700.png as the gel with the lanes and S_800.png as gel 2 (strip 1)."""
    pkg = GelPackage.create(scan700(), "S_700.png")
    pkg.add_strip(scan800(), "S_800.png")
    return pkg


def sha(d: bytes) -> str:
    return hashlib.sha256(d).hexdigest()


def failure(body):
    try:
        body()
    except (OverlayError, ImageError) as e:
        return str(e)
    except Exception as e:   # any other kind of error is a different test result
        return f"{type(e).__name__}: {e}"
    return None


def working(pkg: GelPackage):
    return WorkingImage(SourceImage(pkg.image_data), pkg.project), stacked.strip_images(pkg)


# ---------------------------------------------------------------------------------------------------- the file


RED = [0, 1, 256, 65535, 23424, 6]
GREEN = [4, 369, 0, 65535, 1000, 2]


def test_the_tiff_bytes_are_fixed_and_pinned():
    d = overlay.tiff_data(RED, GREEN, 3, 2)
    assert len(d) == 140 + 3 * 2 * 6
    assert list(d[0:8]) == [0x49, 0x49, 0x2A, 0, 8, 0, 0, 0]
    assert list(d[8:10]) == [10, 0]
    # the first entry (ImageWidth LONG 1 3), BitsPerSample's (SHORT 3 at 134) and Compression's (SHORT 1 = 1, padded)
    assert list(d[10:22]) == [0, 1, 4, 0, 1, 0, 0, 0, 3, 0, 0, 0]
    assert list(d[34:46]) == [2, 1, 3, 0, 3, 0, 0, 0, 134, 0, 0, 0]
    assert list(d[46:58]) == [3, 1, 3, 0, 1, 0, 0, 0, 1, 0, 0, 0]
    assert list(d[130:140]) == [0, 0, 0, 0, 16, 0, 16, 0, 16, 0]
    assert list(d[140:152]) == [0, 0, 4, 0, 0, 0, 1, 0, 0x71, 1, 0, 0]   # (0, 4, 0), (1, 369, 0)
    assert sha(d) == "9ac3dc48eb512dad845105b254b93ea1fa17f9c4e92bf2257170a18798e8e356"


def test_it_reads_back_as_16_bit_rgb_with_the_same_levels():
    w, h = 37, 11
    base = np.array([0, 1, 2, 255, 256, 257, 32767, 32768, 65534, 65535], dtype=np.uint32)
    i = np.arange(w * h, dtype=np.uint32)
    red = ((base[i % 10] + i // 10) & 0xFFFF).astype(np.uint16)
    green = ((i * 4099 + 3) & 0xFFFF).astype(np.uint16)
    s = SourceImage(overlay.tiff_data(red, green, w, h))
    assert s.channels == 3 and s.bits == 16 and s.width == w and s.height == h and s.pixels.dtype == np.uint16

    def planes(img):
        return [img.pixels[..., c].reshape(-1) for c in range(3)]
    back = planes(s)
    assert (back[0] == red).all() and (back[1] == green).all() and not back[2].any()
    # the float colour the figure is made from gives the same levels back (nothing is a level off)
    from gelscribe.core.image import quantized
    q = quantized(s.color)
    assert (q[..., 0].reshape(-1) == red).all() and (q[..., 1].reshape(-1) == green).all()
    # and the same after a turn and a flip, which move the decoded pixels without redrawing them
    turned = planes(s.turned(2).flipped("both"))
    assert (turned[0] == red).all() and (turned[1] == green).all()


def test_levels_are_on_the_16_bit_scale():
    eight = SourceImage(gray_scan(16, 16, lambda x, y: (x * 16 + y) % 256, eight=True))
    want = np.array([((i % 16) * 16 + i // 16) * 257 for i in range(256)], dtype=np.uint16).reshape(16, 16)
    assert (overlay.levels(eight) == want).all()
    sixteen = SourceImage(gray_scan(256, 256, lambda x, y: y * 256 + x))
    assert (overlay.levels(sixteen).reshape(-1) == np.arange(65536)).all()   # every level as itself


def test_the_name_comes_from_the_two_files():
    assert overlay.name("X_700.TIF", "X_800.TIF") == "X_700+800.tif"
    assert overlay.name("X_800.TIF", "X_700.TIF") == "X_800+700.tif"
    assert overlay.name("X_700.tif", "X_710.tif") == "X_700+710.tif"   # a number isn't split
    assert overlay.name("blotA.png", "blotB.png") == "blotA+B.tif"
    assert overlay.name("a.png", "b.png") == "overlay.tif"
    assert overlay.name("X.tif", "X_2.tif") == "overlay.tif"
    assert overlay.name("X.tif", "X.png") == "overlay.tif"


# ---------------------------------------------------------------------------------------------------- channel levels


def color_gel():
    """A colour gel of known levels: R, G, B for pixels 0 and 1 (and two black ones)."""
    d = overlay.tiff_data([400, 65535, 0, 0], [1500, 0, 0, 0], 2, 2)
    p = GelPackage.create(d, "c.tif").project
    p.strict = False
    p.display = DisplaySettings(0.0, 1.0)
    return p, WorkingImage(SourceImage(d), p)


def test_each_channel_goes_through_its_own_range():
    p, w = color_gel()
    p.display.channels = DisplayChannels(ChannelLevels(0, 1000 / 65535), ChannelLevels(1000 / 65535, 3000 / 65535))
    fig = w.figure_image(p)
    px = fig[0, 0:2].reshape(-1).tolist()
    # red 400 of 0...1000 -> 102; green 1500 of 1000...3000 -> 63.75 -> 64; blue 0 through the shared 0...1 -> 0
    assert px == [102, 64, 0, 255, 0, 0]
    assert w.view_image(p, enhance=False)[0, 0:2].reshape(-1).tolist() == px
    # gamma and invert stay shared
    p.display.invert = True
    assert w.figure_image(p)[0, 0].tolist() == [153, 191, 255]


def test_without_channel_ranges_nothing_changes():
    p, w = color_gel()
    p.display.black, p.display.white, p.display.gamma = 0.002, 0.5, 1.3
    t = channel_tables(p.display)
    shared = lookup_table(p.display)
    assert (t[0] == shared).all() and (t[1] == shared).all() and (t[2] == shared).all()
    px = w.figure_image(p).reshape(-1)
    levels = np.array([400, 1500, 0, 65535, 0, 0, 0, 0, 0, 0, 0, 0])
    assert (px == shared[levels]).all()
    # a gray gel ignores channel ranges
    gray = SourceImage(scan800(20, 10)).gray
    d = DisplaySettings(0.0, 0.01)
    before = render_gray(gray, d).copy()
    d.channels = DisplayChannels(ChannelLevels(0.5, 0.6))
    assert (render_gray(gray, d) == before).all()


def test_a_channel_range_is_a_change():
    d = DisplaySettings()
    assert d.is_identity
    d.channels.green = ChannelLevels(0, 1)
    assert not d.is_identity


def test_channels_are_stored_only_when_there_are_some():
    plain = DisplaySettings(0.1, 0.7).to_json()
    assert set(plain) == {"black", "white", "gamma", "invert", "bands_dark"}
    d = DisplaySettings(0.1, 0.7)
    d.channels = DisplayChannels(ChannelLevels(0.0001, 0.36), ChannelLevels(0.00006, 0.0056))
    obj = d.to_json()
    assert set(obj["channels"]) == {"red", "green"}
    assert DisplaySettings.from_json(json.loads(json.dumps(obj))) == d


def test_odd_channel_entries_are_left_out_not_refused():
    def load(channels: str) -> DisplayChannels:
        text = '{"image": "a.png", "display": {"black": 0, "white": 1, "channels": %s}}' % channels
        return GelProject.loads(text).display.channels
    assert load('"loud"').is_empty
    assert load("[1, 2]").is_empty
    some = load('{"red": {"black": "x", "white": 1}, "green": {"black": 0.1, "white": 0.2}, "blue": {"white": 1}, "alpha": 3}')
    assert some == DisplayChannels(green=ChannelLevels(0.1, 0.2))
    wild = load('{"red": {"black": NaN, "white": 1}, "green": {"black": -1e300, "white": 1e300}}')   # put right on load
    assert wild == DisplayChannels(green=ChannelLevels(-10, 10))


# ---------------------------------------------------------------------------------------------------- the gel


def test_it_is_written_into_the_project_and_records_its_sources():
    pkg = pair()
    pkg.project.display.black, pkg.project.display.white = 0.0001, 0.36
    pkg.project.strips[0].display.black, pkg.project.strips[0].display.white = 0.00006, 0.0056
    pkg.project.strips[0].display.bands_dark = False
    k = pkg.add_overlay(None, 1)
    assert k == 2
    s = pkg.project.strips[1]
    assert s.image == "S_700+800.tif" and s.strict is False
    file = pkg.strip_data(2)
    assert s.image_sha256 == sha(file)
    main, other = SourceImage(pkg.image_data), SourceImage(pkg.strip_data(1))
    assert file == overlay.tiff_data(overlay.levels(main), overlay.levels(other), 120, 80)
    assert s.overlay == OverlaySource("S_700.png", "S_800.png", sha(pkg.image_data), sha(pkg.strip_data(1)), linked=True)
    # the red gel's polarity, nothing inverted, and each channel with its gel's range
    d = s.display
    assert d.bands_dark is True and not d.invert and d.gamma == 1 and d.black == 0 and d.white == 1
    assert d.channels == DisplayChannels(ChannelLevels(0.0001, 0.36), ChannelLevels(0.00006, 0.0056))
    # a second one gets a name of its own
    assert pkg.project.strips[pkg.add_overlay(1, None) - 1].image == "S_800+700.tif"
    assert pkg.add_overlay(None, 1) == 4 and pkg.project.strips[3].image == "S_700+800_1.tif"


def test_it_survives_saving_and_the_sources_going_away(tmp_path):
    pkg = pair()
    pkg.add_overlay(None, 1)
    folder = tmp_path / "overlay.gelscribe"
    pkg.write(folder)
    back = GelPackage.read(folder)
    assert back.project == pkg.project and back.project.strips[1].overlay is not None
    assert back.strip_intact(2) is True
    # the scans it was made from taken out and the rest moved: the overlay is an ordinary gel with its own file
    back.remove_strip(1)
    ops.reorder(back.project, [1, 0])
    main, strips = working(back)
    fig = stacked.StackedFigure(back.project, main, strips)
    assert fig.unreadable is None and fig.gel is not None
    assert "Gel 1 was made by GelScribe from S_700.png (red) and S_800.png (green)" in fig.info().description


def test_an_ordinary_project_has_neither_key():
    pkg = pair()
    text = pkg.project.dumps()
    assert "channels" not in text and "overlay" not in text
    # and an odd record is none, never a project that won't open
    obj = json.loads(text)
    obj["strips"][0]["overlay"] = {"red": 5}
    assert GelProject.from_json(obj).strips[0].overlay is None


def test_the_export_note_says_what_it_was_made_from():
    pkg = pair()
    pkg.project.display.black, pkg.project.display.white = 6 / 65535, 23424 / 65535
    pkg.project.strips[0].display.black, pkg.project.strips[0].display.white = 4 / 65535, 369 / 65535
    pkg.add_overlay(None, 1)
    main, strips = working(pkg)
    fig = stacked.StackedFigure(pkg.project, main, strips)
    note = fig.info().description
    assert "Gel 3 was made by GelScribe from S_700.png (red) and S_800.png (green), their levels unchanged." in note
    assert "display range red 6–23424, green 4–369, blue 0–65535 of 65535" in note
    assert "—" not in note   # no em dash
    pkg.project.export_file_names = False
    fig = stacked.StackedFigure(pkg.project, main, strips)
    hidden = fig.info().description
    assert "S_700" not in hidden and f"from the scan with sha256 {sha(pkg.image_data)} (red)" in hidden


def test_every_refusal():
    pkg = pair()
    before = len(pkg.project.strips)
    assert failure(lambda: pkg.add_overlay(None, None)) == "The overlay needs two different gels; gel 1 was given for both red and green."
    assert failure(lambda: pkg.add_overlay(1, 1)) == "The overlay needs two different gels; gel 2 was given for both red and green."
    assert failure(lambda: pkg.add_overlay(None, 5)) == "The overlay needs two of the project's gels."
    pkg.add_strip(color_scan(120, 80), "colour.png")
    assert failure(lambda: pkg.add_overlay(2, None)) == "Gel 3 is a color image. An overlay is made from two gray scans."
    assert failure(lambda: pkg.add_overlay(None, 2)) == "Gel 3 is a color image. An overlay is made from two gray scans."
    pkg.add_strip(scan800(121, 80), "wide.png")
    assert failure(lambda: pkg.add_overlay(None, 3)) == "Gel 1 is 120×80 pixels and gel 4 121×80. An overlay needs two scans of the same size."
    pkg.strip_images["S_800.png"] = b"not an image"
    assert failure(lambda: pkg.add_overlay(None, 1)) == "Gel 2's image (S_800.png) can't be read."
    assert len(pkg.project.strips) == before + 2   # nothing was added by any of them


def same_place(pkg: GelPackage, red, k: int):
    """The overlay's piece in the figure is the red gel's: the same columns, rows, size and alignment."""
    p = pkg.project

    def size(q: GelProject):
        return (120, 80) if q.turn % 2 == 0 else (80, 120)
    sizes = [size(p.strip_project(i + 1)) for i in range(len(p.strips))]
    mw, mh = size(p)
    g = stacked.StackGeometry(p, mw, mh, sizes)
    a, b = g.piece(red), g.piece(k)
    assert a.right - a.left == pytest.approx(b.right - b.left, abs=1e-9) and a.bottom - a.top == b.bottom - b.top
    assert a.source_left == b.source_left and a.source_right == b.source_right and a.source_top == b.source_top
    assert a.scale == b.scale and a.width == b.width and a.height == b.height
    if p.is_side_by_side:
        assert a.top == b.top and a.bottom == b.bottom
    else:
        assert a.left == b.left and a.shift == b.shift

    # and the pixels: the overlay's red channel is the red gel as the figure shows it. Rotation resamples a gray gel in floating
    # point and a colour one in 16-bit integers, a level apart at most, which a steep range shows as 2; a red gel that keeps its
    # original pixels exports them unmapped, so it is compared as it is shown: unrotated, mapped
    def project(s):
        q = copy.deepcopy(p) if s is None else p.strip_project(s)
        q.crop = None
        if q.strict:
            q.strict, q.rotate_deg = False, 0.0
        return q
    pa, pb = project(red), project(k)
    wa = WorkingImage(SourceImage(pkg.image_data if red is None else pkg.strip_data(red)), pa)
    wb = WorkingImage(SourceImage(pkg.strip_data(k)), pb)
    ga, gb = wa.figure_image(pa), wb.figure_image(pb)
    assert ga.shape == gb.shape[:2]
    off = int(np.abs(ga.astype(int) - gb[..., 0].astype(int)).max())
    assert off <= (0 if pa.effective_rotation == 0 else 2)


@pytest.mark.parametrize("side", [False, True])
def test_it_lines_up_with_the_red_gel_when_that_has_the_lanes(side):
    pkg = pair()
    p = pkg.project
    if side:
        ops.set_arrangement(p, "side_by_side")
    p.strict = False
    p.fill_mode = "white"
    p.turn, p.flip = 1, "horizontal"
    p.rotate_deg = 3
    from gelscribe.core.model import PixelRect
    p.crop = PixelRect(10.4, 12.6, 70.2, 100.5)
    if not side:
        p.main_shift = 7
    p.display.black, p.display.white = 0.05, 0.3
    ops.set_dividers(p, [30, 50], 80, 120)
    k = pkg.add_overlay(None, 1)
    s = p.strips[k - 1]
    assert s.turn == 1 and s.flip == "horizontal" and s.rotate_deg == 3 and s.scale == 1 and s.shift == (0 if side else 7)
    assert (s.left, s.top, s.right, s.bottom) == (10, 12, 71, 101)   # the crop's whole pixels
    assert s.lanes == (p.lanes if side else None)
    assert p.lane_alignment(k)[0] == 0 or side
    same_place(pkg, None, k)


@pytest.mark.parametrize("side", [False, True])
@pytest.mark.parametrize("keeps", [False, True])
def test_it_lines_up_with_a_red_gel_that_is_a_strip(side, keeps):
    from gelscribe.core.model import Lanes
    pkg = pair()
    p = pkg.project
    # green is a third gel: with the gel with the lanes in the overlay, that one would be the reference
    green = pkg.add_strip(scan700(), "T.png")
    p.strips[0].same_scan_as = None   # nor is it linked with it as the other channel
    if side:
        ops.set_arrangement(p, "side_by_side")
    p.fill_mode = "white"
    t = p.strips[0]
    t.strict = keeps
    t.turn, t.flip = 2, "vertical"
    t.rotate_deg = -2
    t.top, t.bottom, t.left, t.right = 5, 70, 3, 100
    t.shift, t.scale = 4.5, 1.05
    t.lanes = Lanes(centers=[20, 60], width=30)
    t.display.black, t.display.white = 0.001, 0.004
    k = pkg.add_overlay(1, green)
    s = p.strips[k - 1]
    assert s.turn == 2 and s.flip == "vertical" and (s.top, s.bottom, s.left, s.right) == (5, 70, 3, 100)
    assert s.lanes == Lanes(centers=[20, 60], width=30)
    # what applies to the red gel's pixels: a gel that keeps them has no rotation, a whole-pixel shift and no stretch
    assert s.rotate_deg == (0 if keeps else -2) and s.shift == (5 if keeps else 4.5) and s.scale == (1 if keeps else 1.05)
    same_place(pkg, 1, k)


# ---------------------------------------------------------------------------------------------------- command line


def run(capsys, *args):
    code = cli.main([str(a) for a in args])
    out, err = capsys.readouterr()
    return code, out, err


def project_json(folder: Path) -> dict:
    return json.loads((Path(folder) / "project.json").read_text(encoding="utf-8"))


def test_add_overlay_after_add_gel(tmp_path, capsys):
    (tmp_path / "S_700.png").write_bytes(scan700())
    (tmp_path / "S_800.png").write_bytes(scan800())
    folder = tmp_path / "P.gelscribe"
    assert run(capsys, "new", tmp_path / "S_700.png", "-o", folder)[0] == 0
    code, _, err = run(capsys, "edit", folder, "--add-gel", tmp_path / "S_800.png", "--add-overlay", "1,2")
    assert code == 0, err
    assert "gel 3: S_700+800.tif, gel 1 in red and gel 2 in green" in err
    strips = project_json(folder)["strips"]
    assert len(strips) == 2 and strips[1]["image"] == "S_700+800.tif" and strips[1]["strict"] is False
    o = strips[1]["overlay"]
    assert o["red"] == "S_700.png" and o["green"] == "S_800.png"
    assert o["red_sha256"] == sha((tmp_path / "S_700.png").read_bytes())
    assert set(strips[1]["display"]["channels"]) == {"red", "green"}
    assert (folder / "S_700+800.tif").is_file()
    code, out, _ = run(capsys, "verify", folder)
    assert code == 0 and "Gel 3 was made by GelScribe from S_700.png (red) and S_800.png (green)" in out
    assert run(capsys, "render", folder, "--formats", "png")[0] == 0
    # red and green the other way round, from gels already there
    assert run(capsys, "edit", folder, "--add-overlay", "2,1")[0] == 0
    assert project_json(folder)["strips"][-1]["image"] == "S_800+700.tif"


def test_mistakes_are_refused_and_change_nothing(tmp_path, capsys):
    Image.fromarray(np.arange(620 * 160, dtype=np.uint16).reshape(160, 620)).save(tmp_path / "gel.png")
    Image.fromarray(np.arange(700 * 220, dtype=np.uint16).reshape(220, 700)).save(tmp_path / "other.png")
    folder = tmp_path / "P.gelscribe"
    assert run(capsys, "new", tmp_path / "gel.png", "-o", folder)[0] == 0
    assert run(capsys, "edit", folder, "--add-gel", tmp_path / "other.png")[0] == 0
    before = (folder / "project.json").read_bytes()
    for bad, says in [("1,1", "two different gels"), ("1", "two gel numbers"), ("1,2,3", "two gel numbers"), ("x,2", "two gel numbers"),
                      ("1,9", "there's no gel 9"), ("1,2", "Gel 1 is 620×160 pixels and gel 2 700×220")]:
        code, _, err = run(capsys, "edit", folder, "--add-overlay", bad)
        assert code == 1 and says in err and len(err.strip().splitlines()) == 1, f"{bad}: {err}"
    assert (folder / "project.json").read_bytes() == before
