"""Two-channel overlays: a LI-COR scanner saves one membrane as two registered gray images of the same size (a 700 nm and an
800 nm channel). GelScribe writes the pair into one 16-bit RGB TIFF (the red gel's levels in red, the green gel's in green, blue
0) and adds it as an ordinary gel, lined up with the red gel, so a figure can show both scans and the merge on the same lanes.
The same as the Mac app does it, down to the bytes of the file."""
from __future__ import annotations

import copy
import struct
from pathlib import Path
from typing import Optional

import numpy as np

from . import links
from .image import CMYK_MESSAGE, ImageError, SourceImage, WorkingImage, percentile_65536
from .model import ChannelLevels, DisplayChannels, DisplaySettings, GelProject, OverlaySource


class OverlayError(Exception):
    """Why an overlay can't be made; str() is the message the command line prints."""


def levels(s: SourceImage) -> np.ndarray:
    """A gray image's levels on the 16-bit scale, as stored in its file (not turned, flipped, rotated or cropped): a 16-bit
    value as it is, an 8-bit value times 257. These are round(gray * 65535), which is exact for gray files."""
    return np.clip(np.floor(s.gray.astype(np.float64) * 65535 + 0.5), 0, 65535).astype(np.uint16)


def tiff_data(red, green, width: int, height: int) -> bytes:
    """The overlay file: an uncompressed little-endian 16-bit RGB TIFF in one strip, R = red, G = green, B = 0, rows top to
    bottom. Written by hand to a fixed layout so the Mac app writes the same bytes: the header, a 10-entry IFD at byte 8 that
    ends at byte 134, BitsPerSample (16, 16, 16) at 134, the pixels from 140. red and green: width * height levels each."""
    red = np.ascontiguousarray(red, dtype="<u2").reshape(-1)
    green = np.ascontiguousarray(green, dtype="<u2").reshape(-1)
    if red.size != width * height or green.size != width * height:
        raise ValueError("the two channels need width * height levels each")
    short, long_ = 3, 4
    entries = [(256, long_, 1, width), (257, long_, 1, height), (258, short, 3, 134), (259, short, 1, 1), (262, short, 1, 2),
               (273, long_, 1, 140), (277, short, 1, 3), (278, long_, 1, height), (279, long_, 1, width * height * 6),
               (284, short, 1, 1)]
    out = bytearray(b"II*\x00" + struct.pack("<I", 8) + struct.pack("<H", len(entries)))
    for tag, kind, count, value in entries:
        out += struct.pack("<HHI", tag, kind, count)
        # a single SHORT sits in the first two bytes of the value field; BitsPerSample's three don't fit, so it holds their offset
        out += struct.pack("<HH", value, 0) if kind == short and count == 1 else struct.pack("<I", value)
    out += struct.pack("<I", 0)   # no next IFD
    out += struct.pack("<HHH", 16, 16, 16)
    px = np.zeros((width * height, 3), dtype="<u2")
    px[:, 0], px[:, 1] = red, green
    return bytes(out) + px.tobytes()


def name(red: str, green: str) -> str:
    """The overlay's file name from the two gels' names: X_700.TIF and X_800.TIF (a shared start, then each its own end) make
    X_700+800.tif; names with nothing in common at the start, or where one is all of the other, make overlay.tif. A number is
    never split: X_700 and X_710 share X_, not X_7."""
    a, b = Path(red).stem, Path(green).stem
    n = 0
    while n < len(a) and n < len(b) and a[n] == b[n]:
        n += 1
    while 0 < n < len(a) and n < len(b) and a[n - 1].isnumeric() and (a[n].isnumeric() or b[n].isnumeric()):
        n -= 1
    if not 0 < n < len(a) or n >= len(b):
        return "overlay.tif"
    return a + "+" + b[n:] + ".tif"


def _decode(pkg, k: Optional[int]) -> SourceImage:
    """Gel k's picture (its number in strips; None = the gel with the lanes), as the command line reads it: a file that can't
    be read is "Gel 2's image (b.png) can't be read.", except a float, integer or CMYK image, which says what is wrong."""
    p = pkg.project
    data = pkg.image_data if k is None else pkg.strip_data(k)
    unreadable = ImageError(f"Gel {p.position_of(k) + 1}'s image ({p.image if k is None else p.strips[k - 1].image}) can't be read.")
    if data is None:
        raise unreadable
    try:
        return SourceImage(data)
    except ImageError as e:
        if str(e).startswith("This image has") or str(e) == CMYK_MESSAGE:
            raise
        raise unreadable from None


def add_overlay(pkg, red: Optional[int], green: Optional[int], taken=()) -> int:
    """Makes an overlay of two gray gels (None = the gel with the lanes, k = strip k) and adds it as a new gel at the bottom of
    the stack: a 16-bit RGB TIFF of their levels, red from red and green from green (see tiff_data), named after them. The new
    gel is lined up exactly with the red gel (its turn, flip, rotation, crop, shift and scale), doesn't keep its original
    pixels, and maps its red and green channels through the two gels' own brightness & contrast. taken: other file names to
    keep clear of, as in GelPackage.add_strip. Returns its number in strips. Nothing is added when it raises."""
    p = pkg.project

    def valid(g: Optional[int]) -> bool:
        return g is None or 1 <= g <= len(p.strips)
    if not (valid(red) and valid(green)):
        raise OverlayError("The overlay needs two of the project's gels.")
    rn, gn = p.position_of(red) + 1, p.position_of(green) + 1
    if red == green:
        raise OverlayError(f"The overlay needs two different gels; gel {rn} was given for both red and green.")
    r, g = _decode(pkg, red), _decode(pkg, green)
    for n, s in ((rn, r), (gn, g)):
        if s.channels == 3:
            raise OverlayError(f"Gel {n} is a color image. An overlay is made from two gray scans.")
    if (r.width, r.height) != (g.width, g.height):
        raise OverlayError(f"Gel {rn} is {r.width}×{r.height} pixels and gel {gn} {g.width}×{g.height}. "
                           "An overlay needs two scans of the same size.")
    file = tiff_data(levels(r), levels(g), r.width, r.height)

    def file_name(k: Optional[int]) -> str:
        return p.image if k is None else p.strips[k - 1].image
    before = p.copy()
    k = pkg.add_strip(file, name(file_name(red), file_name(green)), taken)
    p = pkg.project
    s = p.strips[k - 1]
    # lined up with the red gel as the figure shows it: what applies to its pixels, not what is stored but ignored
    if red is not None:
        o = p.strips[red - 1]
        s.turn, s.flip = o.turn, o.flip
        s.rotate_deg = 0.0 if p.is_strict(red) else o.rotate_deg
        s.top, s.bottom, s.left, s.right = o.top, o.bottom, o.left, o.right
        s.shift, s.scale = p.effective_alignment(red)
        s.lanes = copy.deepcopy(o.lanes)
    else:
        s.turn, s.flip = p.turn, p.flip
        s.rotate_deg = p.effective_rotation
        if p.crop is not None:   # the crop's whole pixels as its rows and columns; without one both show the whole gel
            w, h = (r.width, r.height) if p.turn % 2 == 0 else (r.height, r.width)
            c = p.effective_crop(w, h)
            s.left, s.right, s.top, s.bottom = c.x0, c.x1, c.y0, c.y1
        # stacked, a gel's shift is its place in the figure and the gel with the lanes sits at its own; side by side it is a
        # vertical place against the gel with the lanes, where 0 lines the tops up
        s.shift = 0.0 if p.is_side_by_side else p.effective_main_shift
        s.scale = 1.0
        if p.is_side_by_side:   # its own lanes, the same as the gel with the lanes'
            s.lanes = copy.deepcopy(p.lanes)
    s.strict = False
    rd = p.display if red is None else p.strips[red - 1].display
    gd = p.display if green is None else p.strips[green - 1].display
    s.display = DisplaySettings(0.0, 1.0, 1.0, False, rd.bands_dark,
                                DisplayChannels(ChannelLevels(rd.black, rd.white, _starts_inverted(r)),
                                                ChannelLevels(gd.black, gd.white, _starts_inverted(g))))
    s.overlay = OverlaySource(file_name(red), file_name(green), r.sha256, g.sha256, linked=True)
    # linked from the start: the gels are made like the reference. When that would rotate a gel that keeps its original pixels, the
    # overlay is made unlinked instead (its switch then says why when it is turned on)
    try:
        links.adopt(p, links.following_links(p, before, k, pkg.file_size))
    except links.LinkError:
        s.overlay.linked = False
        links.copy_ticks(p, red, [k])   # it is lined up with the red gel, so its ticks fit
        s.own_ladder = p.ladder is not None and any(b.strip == k for b in p.ladder.bands)
    return k


def _starts_inverted(s: SourceImage) -> bool:
    """Whether an overlay shows this scan inverted, so that its bands are bright: added together, colours only read right on black. The
    picture decides, not the gel's bands_dark, which is copied to every added gel. A raw LI-COR scan is bright on dark by nature, and
    a scan that doesn't clearly look one way is left as it is."""
    if s.counts_from_float:
        return False
    a = WorkingImage(s, GelProject(image="")).analysis
    lo, hi, mid = (percentile_65536(a, q) for q in (0.1, 99.9, 50))
    return hi > lo and (mid - lo) / (hi - lo) > 0.55


def note(p: GelProject, k: Optional[int]) -> Optional[str]:
    """What to say of an overlay gel that shows one or both scans inverted, None for any other gel."""
    if k is None or not 1 <= k <= len(p.strips) or p.strips[k - 1].overlay is None:
        return None
    c = p.strips[k - 1].display.channels
    red, green = c.red is not None and c.red.invert, c.green is not None and c.green.invert
    if red and green:
        return "Shown inverted: bands are dark on light in both scans."
    if red or green:
        return f"{'Red' if red else 'Green'} channel shown inverted: its bands are dark on light."
    return None
