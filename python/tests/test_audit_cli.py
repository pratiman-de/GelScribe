"""The command line on what the audit before 1.0.0 found: where files go, what it says when it did less than was asked, tables of
measurements, control characters, lanes that lean. The same cases as the Mac's AuditCliTests and the command line part of
DetectFixTests; the lock is in test_project_lock.py."""
import io
import json

import numpy as np
import pytest
from PIL import Image

from gelscribe.core.model import LaneDivider, PixelRect
from gelscribe.core.package import GelPackage
from kit import DIVIDERS, LANES, Bench, files, gel_pixels, gel_png, png, ticks, tiff

MES = [140, 115, 80, 70, 50, 40, 30, 25, 15, 10]
LADDER_ROWS = [81, 101, 140, 180, 225, 271, 328, 371, 448, 528]


@pytest.fixture
def b(tmp_path):
    return Bench(tmp_path)


def block(value, background=60000) -> bytes:
    """A 16-bit gray picture, 300 x 200, with one flat block: columns 100 to 140, rows 80 to 100."""
    a = np.full((200, 300), background, np.uint16)
    a[80:100, 100:140] = value
    return tiff(a)


def table(text) -> list:
    return [line.split(",") for line in text.splitlines()[1:]]


def picture(path) -> np.ndarray:
    return np.asarray(Image.open(path))


# ---------------------------------------------------------------------------------------------------- where files go


def test_the_measurements_never_replace_a_scan_or_go_into_a_project(b):
    b.lanes()
    b.ok("edit", "P.gelscribe", "--box", "40,50,80,70")
    b.ok("edit", "P.gelscribe", "--add-figure", "other.png")
    b.ok("new", "gel.png", "-o", "Q.gelscribe")
    before = [files(b.dir), files(b.file("P.gelscribe")), files(b.file("Q.gelscribe"))]
    places = {"P.gelscribe/gel.png": "inside the project", "P.gelscribe/new.csv": "inside the project",
              "Q.gelscribe/x.csv": "inside a GelScribe project", "Q.gelscribe": "inside a GelScribe project", "gel.png": "original image",
              "other.png": "original image", ".": "is a folder", "none/x.csv": "none doesn't exist"}
    if b.file("p.GelScribe").exists():   # a disk that takes either case
        places["p.GelScribe/x.csv"] = "inside"
    for path, said in places.items():
        r = b.run("edit", "P.gelscribe", "--title", "Changed", "--measurements", path)
        assert r.status == 1 and said in r.err, f"{path}: {r.err}"
    assert [files(b.dir), files(b.file("P.gelscribe")), files(b.file("Q.gelscribe"))] == before   # a wrong path changes nothing
    b.ok("edit", "P.gelscribe", "--measurements", "out.csv")
    b.ok("edit", "P.gelscribe", "--measurements", "out.csv")   # its own table may be replaced
    assert len(table(b.file("out.csv").read_text(encoding="utf-8"))) == 1
    b.file("bare.json").write_bytes(b.bytes("Q.gelscribe"))   # a bare config is the project itself
    assert "it's the project" in b.run("edit", "bare.json", "--measurements", "bare.json").err
    b.ok("new", "gel.png", "-o", "plain")   # a project folder without the extension is one too
    assert "inside the project" in b.run("edit", "plain", "--measurements", "plain/new.csv").err
    # the other commands that write: not into another project either
    assert "inside a GelScribe project" in b.run("render", "P.gelscribe", "-o", "Q.gelscribe/x").err
    assert "inside another one" in b.run("new", "other.png", "-o", "Q.gelscribe/R.gelscribe").err


def test_each_figures_files_have_its_name(b):
    def made(*args) -> str:
        return b.ok("render", "P.gelscribe", *args, "--formats", "svg").out.strip().replace("\\", "/").rsplit("/", 1)[-1]
    b.lanes()
    assert made() == "P.figure.svg" and made("--gel", 1) == "P - Gel 1.svg"   # one figure
    b.ok("edit", "P.gelscribe", "--add-figure", "other.png", "--figure-name", "Loading")
    b.ok("edit", "P.gelscribe", "--figure", 1, "--figure-name", "Blot")
    assert made("--figure", 1) == "P - Blot.svg" and made("--figure", 2) == "P - Loading.svg"
    assert made("--figure", 2, "--gel", 1) == "P - Loading - Gel 1.svg"
    # -o x.png is x.png, and a folder that isn't there is the one named
    b.ok("render", "P.gelscribe", "-o", "x.png", "--formats", "png")
    assert b.file("x.png").exists() and not b.file("x.png.png").exists()
    assert made("-o", "v1.2") == "v1.2.svg"
    r = b.run("render", "P.gelscribe", "-o", "none/x", "--formats", "svg")
    assert r.status == 1 and r.err.endswith("none doesn't exist\n")


# ---------------------------------------------------------------------------------------------------- what it says


def test_a_stacked_gel_has_no_lanes_of_its_own(b):
    b.lanes()
    b.ok("edit", "P.gelscribe", "--add-gel", "other.png")
    before = b.bytes()
    for lanes in (["--dividers", "100,200"], ["--auto-lanes", 3]):
        r = b.run("edit", "P.gelscribe", "--gel", 2, *lanes)
        assert r.status == 1 and "Leave --gel out" in r.err
    assert b.bytes() == before
    # the gel with the lanes may be named, and lanes placed while another gel is lined up with them are said to be the figure's
    b.ok("edit", "P.gelscribe", "--gel", 1, "--dividers", DIVIDERS)
    assert "placed on gel 1" in b.ok("edit", "P.gelscribe", "--dividers", DIVIDERS, "--gel", 2, "--align", "auto").err
    b.ok("edit", "P.gelscribe", "--arrangement", "side-by-side")   # side by side every gel has its own
    b.ok("edit", "P.gelscribe", "--gel", 2, "--dividers", "132,202")
    p = b.project()
    assert len(p.strips[0].lanes.dividers) == 2 and len(p.lanes.dividers) == 7


def test_names_from_another_gel_are_said_to_need_placing(b):
    b.lanes()
    b.ok("edit", "P.gelscribe", "--name", "Protein X@60", "--name", "Protein Y@110")
    b.ok("new", "other.png", "-o", "Q.gelscribe")
    assert "2 band names were carried over at their old rows" in b.ok("edit", "Q.gelscribe", "--scheme-from", "P.gelscribe").err
    assert "carried over" not in b.ok("edit", "Q.gelscribe", "--scheme-from", "P.gelscribe", "--with-positions").err


def test_control_characters_never_reach_a_project(b):
    b.lanes()
    b.ok("edit", "P.gelscribe", "--title", "a\x01b", "--name", "N\x07@60", "--box", "40,50,80,70:B\x02", "--figure-name", "G\x01",
         "--labels", "L\x02|x\x01y")
    assert b"\\u00" not in b.bytes() and not any(c < 32 and c not in b"\n\r\t" for c in b.bytes())
    p = b.project()
    assert p.title == "ab" and [a.text for a in p.annotations] == ["N"] and [x.name for x in p.measure.boxes] == ["B"]
    assert p.figure_name == "G" and p.rows[0].labels[:2] == ["L", "xy"]


def test_it_says_what_it_did_differently(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    assert "no lanes yet, so the labels don't show" in b.ok("edit", "P.gelscribe", "--labels", "a|b").err
    assert "no lane dividers yet" in b.ok("edit", "P.gelscribe", "--crop", "fit").err
    before = b.bytes()
    for args, said in ((["--dividers", "100,200,100"], "two dividers are at the same place (x 100)"),
                       (["--crop", "700,500,900,900"], "outside the image"), (["--box", "700,10,800,50"], "outside the gel")):
        r = b.run("edit", "P.gelscribe", *args)
        assert r.status == 1 and said in r.err, f"{args}: {r.err}"
    assert b.bytes() == before
    assert "cut to 0,10,300,150" in b.ok("edit", "P.gelscribe", "--crop", "-20,10,300,150").err
    assert "cut to 600,100,620,150" in b.ok("edit", "P.gelscribe", "--box", "600,100,700,150").err
    assert b.project().measure.boxes[-1].rect == PixelRect(600, 100, 620, 150)
    clean = b.ok("edit", "P.gelscribe", "--dividers", DIVIDERS, "--labels", "a|b|c|d|e|f|g|h", "--crop", "0,0,620,160", "--clear-boxes",
                 "--box", "40,50,80,70")
    assert clean.err == ""
    rows = ",".join(str(12 * i) for i in range(1, 13))   # more ticks than the ladder has sizes
    r = b.ok("edit", "P.gelscribe", "--no-snap", "--ticks", rows, "--preset", "thermo-pageruler-prestained")
    assert "2 ticks got no size: the ladder's list has 10 sizes" in r.err
    assert b.ok("edit", "P.gelscribe", "--no-snap", "--ticks", "60,110").err == ""
    assert b.ok("edit", "P.gelscribe", "--turn", 180).err == ""   # a half turn keeps everything, a quarter turn doesn't
    assert "cleared the crop, 7 lane dividers, 2 ticks" in b.ok("edit", "P.gelscribe", "--turn", 90).err
    assert b.ok("edit", "P.gelscribe", "--turn", 90).err == ""   # nothing left to clear


def test_a_mistake_in_the_command_says_what_it_is_and_where_the_help_is(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    r = b.run("edit", "P.gelscribe", "--bogus", 3)
    assert r.status == 2 and r.err == "gelscribe: unknown option --bogus\nSee `gelscribe help` for every command and option.\n"
    r = b.run("bogus")
    assert r.status == 2 and r.err.endswith("See `gelscribe help` for every command and option.\n") and len(r.err.splitlines()) == 2
    out = b.ok("help").out
    assert "turns the gel counterclockwise" in out and "else like the red scan" in out and "else like gel RED" in out
    before = b.bytes()
    r = b.run("edit", "P.gelscribe", "--dividers", "95,165", "--auto-lanes", 8)
    assert r.status == 2 and "--dividers and --auto-lanes don't go together" in r.err and b.bytes() == before


def test_what_the_files_themselves_ask_for_is_said(b):
    out = io.BytesIO()
    exif = Image.Exif()
    exif[274] = 3   # to be shown upside down
    Image.fromarray(gel_pixels(620, 160, LANES, [60])).save(out, "TIFF", exif=exif)
    b.file("half.tif").write_bytes(out.getvalue())
    assert "half.tif: Shown turned 180°" in b.ok("new", "half.tif", "-o", "H.gelscribe").err
    b.lanes()
    assert "orientation tag" in b.ok("edit", "P.gelscribe", "--add-gel", "half.tif").err
    assert "orientation tag" in b.ok("edit", "P.gelscribe", "--add-figure", "half.tif").err
    # two scans with dark bands: the overlay shows them inverted, and says so
    b.file("gel2.png").write_bytes(b.file("gel.png").read_bytes())
    b.ok("new", "gel.png", "-o", "O.gelscribe")
    assert "gel 3: Shown inverted" in b.ok("edit", "O.gelscribe", "--add-gel", "gel2.png", "--add-overlay", "1,2").err


def test_rows_are_printed_as_whole_numbers(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--crop", "0,40.3,620,150.7")
    r = b.ok("edit", "P.gelscribe", "--name", "x@10.26")
    assert "row 10 is outside" in r.err and "moved to " in r.err and "." not in r.err


def test_keeping_original_pixels_on_a_rotated_linked_gel_says_why_not(b):
    for n in ("S_700.tif", "S_800.tif"):
        b.file(n).write_bytes(block(40000))
    b.ok("new", "S_700.tif", "-o", "P.gelscribe")
    for args in (["--add-gel", "S_800.tif"], ["--strict", "off"], ["--gel", 2, "--strict", "off"], ["--rotate", 2]):
        b.ok("edit", "P.gelscribe", *args)
    before = b.bytes()
    for gel in ([], ["--gel", 2]):
        r = b.run("edit", "P.gelscribe", *gel, "--strict", "on")
        assert r.status == 1 and "rotated by 2 degrees" in r.err and b.bytes() == before
    b.ok("edit", "P.gelscribe", "--rotate", 0)
    b.ok("edit", "P.gelscribe", "--gel", 2, "--strict", "on")


# ---------------------------------------------------------------------------------------------------- finding and measuring


def test_a_tick_and_a_name_snap_in_lanes_that_lean(b):
    # lanes 70 px apart that lean 60 px over 300 rows: at the crop's top, lane 4's centre is over lane 3's band
    pkg = GelPackage.create(png(gel_pixels(640, 300, [60 + 70 * i for i in range(7)], [230], lean=0.2)), "lean.png")
    pkg.project.lanes.dividers = [LaneDivider(95 + 70 * i, 155 + 70 * i, 40) for i in range(6)]
    pkg.project.sync_lane_centers(640, 300)
    pkg.write(b.file("P.gelscribe"))
    b.ok("edit", "P.gelscribe", "--find-ladder", 4)
    assert [round(t.y) for t in ticks(b.project())] == [pytest.approx(248, abs=2)]
    b.ok("edit", "P.gelscribe", "--ticks", 245)   # (the ladder is lane 4 now)
    assert [t.y for t in ticks(b.project())] == [pytest.approx(248, abs=2)]


@pytest.mark.parametrize("faint, want", [(1500, MES), (0, [s for s in MES if s != 70])])
def test_find_ladder_with_a_preset_in_the_same_command_checks_the_spacing(b, faint, want):
    yy, xx = np.mgrid[0:600, 0:300]   # a ladder in the first of three lanes, dark on light, its fourth band faint or missing
    down = sum((faint if i == 3 else 40000) * np.exp(-((yy - r) / 3) ** 2 / 2) for i, r in enumerate(LADDER_ROWS))
    noise = np.random.default_rng(3).normal(0, 40, yy.shape)
    b.file("S.tif").write_bytes(tiff((60000 + noise - np.minimum(down, 50000) * (np.abs(xx - 50) <= 22)).astype(np.uint16)))
    b.ok("new", "S.tif", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--dividers", "100,200")
    for _ in range(2):   # the same command again changes nothing
        r = b.ok("edit", "P.gelscribe", "--find-ladder", 1, "--preset", "thermo-pageruler-prestained", "--system", "bt-4-12-mes")
        assert [t.size for t in ticks(b.project())] == want
        assert "guesses" in r.err


def test_find_ladder_without_a_list_says_there_are_no_sizes(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    r = b.ok("edit", "P.gelscribe", "--dividers", DIVIDERS, "--find-ladder", 1)
    assert "guesses" not in r.err and "--preset" in r.err


def test_the_table_measures_each_box_on_its_own_gel(b):
    for n, v in ((1, 40000), (2, 30000), (3, 20000)):
        b.file(f"g{n}.tif").write_bytes(block(v))
    b.ok("new", "g1.tif", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--add-gel", "g2.tif", "--add-gel", "g3.tif")
    for n in (1, 2, 3):
        b.ok("edit", "P.gelscribe", "--gel", n, "--box", f"100,80,140,100:g{n}")
    rows = table(b.ok("edit", "P.gelscribe", "--measurements", "-").out)
    assert [(r[0], r[9], r[11]) for r in rows] == [("g1", "40000", "16000000"), ("g2", "30000", "24000000"), ("g3", "20000", "32000000")]
    # a gel that can't be read: the others are written, and it says so and fails
    b.file("P.gelscribe/g2.tif").write_bytes(b"not an image")
    r = b.run("edit", "P.gelscribe", "--measurements", "m.csv")
    assert r.status == 1 and "g2.tif" in r.err and "can't be read" in r.err
    assert [r[0] for r in table(b.file("m.csv").read_text(encoding="utf-8"))] == ["g1", "g3"]
    r = b.run("edit", "P.gelscribe", "--measurements", "-")
    assert r.status == 1 and [x[0] for x in table(r.out)] == ["g1", "g3"]


def test_a_gel_on_its_own_needs_only_its_own_image(b):
    b.file("g1.tif").write_bytes(block(40000))
    b.file("g2.tif").write_bytes(block(30000))
    b.ok("new", "g1.tif", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--add-gel", "g2.tif", "--dividers", "100,200")
    b.ok("render", "P.gelscribe", "--gel", 2, "--formats", "png", "-o", "whole")
    b.file("P.gelscribe/g1.tif").write_bytes(b"not an image")
    assert "g1.tif" in b.ok("render", "P.gelscribe", "--gel", 2, "--formats", "png", "-o", "alone").err   # says gel 1's size was assumed
    assert np.array_equal(picture(b.file("whole.png")), picture(b.file("alone.png")))
    r = b.run("render", "P.gelscribe", "--gel", 1, "--formats", "png", "-o", "one")
    assert r.status == 1 and "Gel 1's image (g1.tif) can't be read." in r.err


def test_detect_and_auto_lanes_find_bright_and_narrow_lanes(b):
    yy, xx = np.mgrid[0:200, 0:840]   # 13 bright lanes 60 px apart, as whole-number floats
    lane = np.any([(xx >= 60 * n - 22) & (xx < 60 * n + 22) for n in range(1, 14)], axis=0)
    band = np.any([np.abs(yy - r) < 5 for r in (50, 100, 150)], axis=0)
    b.file("bright.tif").write_bytes(tiff(np.where(lane, np.where(band, 9000, 600), 300).astype(np.float32)))
    found = json.loads(b.ok("detect", "bright.tif").out)
    assert found["lane_centers"] == [pytest.approx(60 * n, abs=5) for n in range(1, 14)] and len(found["lane1_bands"]) == 3
    b.file("narrow.png").write_bytes(gel_png(900, 160, [30 + 33.5 * i for i in range(26)], [50, 90]))
    b.ok("new", "narrow.png", "-o", "N.gelscribe")
    r = b.ok("edit", "N.gelscribe", "--auto-lanes", 26)
    assert r.out.startswith("26 lanes") and r.err == ""
