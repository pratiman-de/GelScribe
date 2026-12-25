"""The gray a color image is measured in. The expected values were measured with the Mac app's command line on flat patches."""
import numpy as np
import pytest

from gelscribe.core.image import SourceImage
from gelscribe.core.rgb_gray import gray_of
from kit import png

PATCHES = [((255, 0, 0), 129.80), ((0, 255, 0), 220.16), ((0, 0, 255), 69.63), ((255, 255, 0), 248.08), ((243, 8, 36), 124.19),
           ((79, 222, 108), 195.70), ((192, 214, 137), 205.60), ((34, 98, 103), 88.79)]


@pytest.mark.parametrize("rgb,expected", PATCHES)
def test_a_color_has_the_brightness_the_mac_gives_it(rgb, expected):
    got = gray_of(np.full((3, 4, 3), rgb, np.float32) / 255)
    assert got.shape == (3, 4) and got.dtype == np.float32
    assert float(got[1, 1]) * 255 == pytest.approx(expected, abs=0.05)


def test_gray_pixels_keep_their_values_exactly():
    v = np.arange(65536, dtype=np.float32).reshape(256, 256) / 65535
    assert np.array_equal(gray_of(np.dstack([v] * 3)), v)


def test_a_damaged_color_profile_is_read_as_srgb():
    a = np.random.default_rng(0).random((5, 7, 3), np.float32)
    plain = gray_of(a)
    for icc in (b"", b"x" * 20, b"\0" * 16 + b"RGB " + b"\0" * 108 + b"\0\0\0\x09", b"\0" * 16 + b"GRAY" + b"\0" * 200):
        assert np.array_equal(gray_of(a, icc), plain)


def test_an_opened_color_image_uses_it():
    a = np.zeros((6, 8, 3), np.uint8)
    a[..., 0] = 255
    image = SourceImage(png(a))
    assert image.channels == 3
    assert float(image.gray[2, 2]) * 255 == pytest.approx(129.80, abs=0.05)
    assert np.array_equal(image.color[2, 2], [1, 0, 0])   # the figure keeps the color
