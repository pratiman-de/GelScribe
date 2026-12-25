"""The gray an RGB image is measured and searched in: its brightness as the Mac's color management computes it, so both versions
find the same bands and measure the same numbers. The figure itself keeps the image's own colors."""
from __future__ import annotations

import struct
from typing import Callable, Optional

import numpy as np

#: how much of the brightness each channel of an sRGB image carries (the Y of its primaries in an ICC profile)
SRGB_WEIGHTS = (0.2225, 0.7169, 0.0606)
Curve = Callable[[np.ndarray], np.ndarray]


def _srgb_to_light(v: np.ndarray) -> np.ndarray:
    return np.where(v <= 0.04045, v / 12.92, ((v + 0.055) / 1.055) ** 2.4)


def _light_to_srgb(y: np.ndarray) -> np.ndarray:
    return np.where(y <= 0.0031308, y * 12.92, 1.055 * np.maximum(y, 0.0031308) ** (1 / 2.4) - 0.055)


def _curve(d: bytes) -> Optional[Curve]:
    """A profile's tone curve, from stored value to light, both 0…1. None for a kind that isn't known here."""
    if d[:4] == b"curv":
        n = struct.unpack(">I", d[8:12])[0]
        if n == 0:
            return lambda v: v
        if n == 1:
            g = struct.unpack(">H", d[12:14])[0] / 256
            return lambda v: v ** g
        table = np.frombuffer(d, ">u2", n, 12).astype(np.float64) / 65535
        return lambda v: np.interp(v, np.linspace(0, 1, n), table)
    if d[:4] == b"para":
        kind = struct.unpack(">H", d[8:10])[0]
        if kind > 4:
            return None
        count = (1, 3, 4, 5, 7)[kind]
        g, a, b, c, x, e, f = ([p / 65536 for p in struct.unpack(f">{count}i", d[12:12 + 4 * count])] + [0.0] * 7)[:7]
        if kind == 0:
            return lambda v: v ** g
        if kind in (1, 2):   # below -b/a there is only c (0 for kind 1)
            return lambda v: np.where(a * v + b >= 0, np.maximum(a * v + b, 0) ** g, 0) + c
        return lambda v: np.where(v >= x, np.maximum(a * v + b, 0) ** g + e, c * v + f)
    return None


def _profile(icc: Optional[bytes]) -> tuple[tuple[float, float, float], tuple[Curve, Curve, Curve]]:
    """The channels' weights and tone curves in an embedded RGB profile; sRGB's without one, or when it can't be used."""
    srgb = SRGB_WEIGHTS, (_srgb_to_light,) * 3
    try:
        if not icc or icc[16:20] != b"RGB ":
            return srgb
        tags = {}
        for i in range(min(struct.unpack(">I", icc[128:132])[0], 200)):
            name, at, size = struct.unpack(">4sII", icc[132 + 12 * i:144 + 12 * i])
            tags[name] = icc[at:at + size]
        weights = [struct.unpack(">i", tags[c + b"XYZ"][12:16])[0] / 65536 for c in (b"r", b"g", b"b")]
        curves = [_curve(tags[c + b"TRC"]) for c in (b"r", b"g", b"b")]
        total = sum(weights)
        if min(weights) < 0 or not 0.9 < total < 1.1 or None in curves:
            return srgb
        return tuple(w / total for w in weights), tuple(curves)
    except (KeyError, struct.error, ValueError, IndexError):
        return srgb


def gray_of(rgb: np.ndarray, icc: Optional[bytes] = None) -> np.ndarray:
    """The gray (float32, 0…1) of an RGB picture with values 0…1, (h, w, 3). With sRGB's tone curve, a pixel that
    is gray already keeps its value."""
    weights, curves = _profile(icc)
    steps = np.linspace(0, 1, 65536)
    tables = [(w * c(steps)).astype(np.float32) for w, c in zip(weights, curves)]
    keeps_gray = all(np.abs(_light_to_srgb(c(steps)) - steps).max() < 0.002 for c in curves)   # sRGB's own curve, or Display P3's
    back = _light_to_srgb(steps ** 2).astype(np.float32)   # over the square root of the light: dark values get enough steps
    out = np.empty(rgb.shape[:2], np.float32)
    for y in range(0, rgb.shape[0], 256):   # in bands of rows, so a large scan needs little memory
        a = np.clip(np.nan_to_num(rgb[y:y + 256]), 0, 1)
        at = (a * 65535 + 0.5).astype(np.uint16)
        light = tables[0][at[..., 0]] + tables[1][at[..., 1]] + tables[2][at[..., 2]]
        g = back[(np.sqrt(np.clip(light, 0, 1)) * 65535 + 0.5).astype(np.uint16)]
        if keeps_gray:   # exactly the value it has, not one step off
            g = np.where((at[..., 0] == at[..., 1]) & (at[..., 1] == at[..., 2]), a[..., 0], g)
        out[y:y + 256] = g
    return out
