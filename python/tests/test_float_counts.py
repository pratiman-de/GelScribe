"""Scanner counts stored as floating-point numbers (LI-COR Image Studio's raw TIFFs: 16-bit floats, in tiles) open as the
16-bit integers they are. The same cases as the Mac tests (FloatCountsTests.swift); every image is made in code."""
import io
import json

import numpy as np
import pytest
import tifffile

from gelscribe import cli
from gelscribe.core import ops
from gelscribe.core.image import ImageError, SourceImage, WorkingImage
from gelscribe.core.model import BandBox, PixelRect
from gelscribe.core.package import GelPackage


def float_tiff(values, dtype=np.float16, big_endian=False) -> bytes:
    """A gray floating-point TIFF in 16 x 16 tiles, the way the scanner writes them."""
    buf = io.BytesIO()
    with np.errstate(over="ignore"):
        arr = np.asarray(values, dtype=np.float64).astype(dtype)
    tifffile.imwrite(buf, arr, photometric="minisblack", tile=(16, 16), byteorder=">" if big_endian else "<")
    return buf.getvalue()


def message(bits: int) -> str:
    return (f"This image has {bits}-bit floating-point values, which GelScribe doesn't support. Export it from your "
            "scanner's software as a 16-bit TIFF and open that.")


#: 40 x 24 counts: a ramp that passes the sizes where a 16-bit float's steps grow (1024, 2048 …), all whole numbers it holds
RAMP = np.array([i if i < 600 else min(65504, (i - 599) * 1024) for i in range(960)], dtype=np.float64).reshape(24, 40)


def test_whole_number_counts_open_as_the_16_bit_integers_they_are():
    for big in (False, True):
        s = SourceImage(float_tiff(RAMP, big_endian=big))
        assert s.pixels.dtype == np.uint16 and s.pixels.shape == (24, 40) and s.bits == 16 and s.channels == 1
        assert s.scale.max_value == 65535 and not s.scale.inverted and s.counts_from_float and not s.is_float
        assert (s.pixels == RAMP).all()
        assert ((s.gray * 65535).astype(np.int64) == RAMP).all()
    wide = SourceImage(float_tiff(RAMP, dtype=np.float32))   # 32-bit floats of whole numbers too
    assert wide.bits == 16 and wide.counts_from_float and (wide.pixels == RAMP).all()
    buf = io.BytesIO()
    tifffile.imwrite(buf, RAMP.astype(np.uint16), photometric="minisblack")
    assert not SourceImage(buf.getvalue()).counts_from_float


def test_a_saturated_pixel_is_the_top_of_the_scale():
    v = RAMP.copy()
    v[5, 7] = np.inf
    s = SourceImage(float_tiff(v))
    assert s.pixels[5, 7] == 65535 and s.pixels[5, 8] == RAMP[5, 8]


def test_other_floating_point_images_are_still_refused():
    for odd in (0.5, -3, np.nan, -np.inf):
        v = RAMP.copy()
        v[2, 20] = odd
        with pytest.raises(ImageError) as e:
            SourceImage(float_tiff(v))
        assert str(e.value) == message(16), odd
    for odd in (0.5, 70000, np.inf):   # 32-bit floats have no need of infinity for a saturated count
        v = RAMP.copy()
        v[2, 20] = odd
        with pytest.raises(ImageError) as e:
            SourceImage(float_tiff(v, dtype=np.float32))
        assert str(e.value) == message(32), odd
    with pytest.raises(ImageError, match="64-bit floating-point"):   # and 64-bit ones stay refused whatever they hold
        SourceImage(float_tiff(RAMP, dtype=np.float64))
    rgb = np.stack([RAMP, RAMP, RAMP], axis=-1).astype(np.float32)   # only gray scans are counts
    buf = io.BytesIO()
    tifffile.imwrite(buf, rgb, photometric="rgb")
    with pytest.raises(ImageError, match="32-bit floating-point"):
        SourceImage(buf.getvalue())


def scan(background, band) -> bytes:
    """64 x 48: background everywhere, three bands of `band` counts, and one saturated speck."""
    v = np.full((48, 64), background, dtype=np.float64)
    for y in (10, 11, 24, 25, 38, 39):
        v[y, 8:56] = band
    v[3, 2] = np.inf
    return float_tiff(v)


def test_a_new_project_starts_at_the_auto_range_with_the_polarity_of_the_picture():
    bright = GelPackage.create(scan(80, 500), "raw.tif").project
    assert bright.display.black == 80 / 65535 and bright.display.white == 500 / 65535   # not 80 to the speck's 65535
    assert not bright.display.bands_dark and not bright.display.invert and bright.display.gamma == 1
    dark = GelPackage.create(scan(3000, 400), "raw.tif").project
    assert dark.display.black == 400 / 65535 and dark.display.white == 3000 / 65535 and dark.display.bands_dark
    # a second gel takes the first one's polarity, and its own Auto range
    pkg = GelPackage.create(scan(80, 500), "a.tif")
    pkg.add_strip(scan(60, 900), "b.tif")
    d = pkg.project.strips[0].display
    assert d.black == 60 / 65535 and d.white == 900 / 65535 and not d.bands_dark


def test_the_speck_counts_as_saturated_when_measured():
    pkg = GelPackage.create(scan(80, 500), "raw.tif")
    pkg.project.measure.boxes = [BandBox(PixelRect(0, 0, 6, 6), name="speck"), BandBox(PixelRect(8, 8, 56, 14), name="band")]
    w = WorkingImage(SourceImage(pkg.image_data), pkg.project)
    rows = ops.measure_all(pkg.project, lambda strip: w)
    assert [r.saturated for r in rows] == [1, 0]
    assert rows[1].background == 80 and rows[1].signal == 2 * 48 * (500 - 80)


def test_the_tool_makes_a_project_from_a_raw_scan(tmp_path, capsys):
    f = tmp_path / "raw.tif"
    f.write_bytes(scan(80, 500))
    assert cli.main(["new", str(f), "-o", str(tmp_path / "raw.gelscribe")]) == 0
    capsys.readouterr()
    d = json.loads((tmp_path / "raw.gelscribe" / "project.json").read_text())["display"]
    assert d["bands_dark"] is False and d["white"] == 500 / 65535
    assert (tmp_path / "raw.gelscribe" / "raw.tif").read_bytes() == f.read_bytes()   # the file itself is kept as it is
