#!/usr/bin/env python3
"""Draws a pixel ruler over a gel, so positions for the gelscribe command line can be read off by eye.

  ruler.py PROJECT.gelscribe OUT.png [--step 50] [--region X0,Y0,X1,Y1] [--gel N] [--figure N] [--width 1800]
  ruler.py IMAGE.png OUT.png ...

With a project, the image is shown the way GelScribe uses it for positions (turn, then flip, then rotation),
cut to the gel's crop, with the lane dividers (green), ladder ticks (cyan) and band names (magenta) already
there. The numbers on the ruler are always image pixels, the same ones `gelscribe edit` takes, however much the
picture is scaled down. --region zooms into part of the image; --gel N shows gel N, counted from the top (or the
left), the one `render --gel N` shows and `edit --gel N` acts on. Without it, the gel with the lanes is shown,
the one `edit` acts on without --gel. Needs Pillow (pip install pillow). HEIC isn't readable here: convert it first (on a Mac: sips -s format png).
"""
import argparse
import array
import io
import json
import math
import os
import struct
import sys
import zlib

from PIL import Image, ImageDraw, ImageFont, ImageOps, UnidentifiedImageError


def float_tiff(path):
    """A gray TIFF of 16- or 32-bit floats, in tiles or strips, as an "F" image: LI-COR's raw scans, which Pillow doesn't
    open. None when the file is anything else."""
    with open(path, "rb") as fh:
        data = fh.read()
    end = {b"II*\0": "<", b"MM\0*": ">"}.get(data[:4])
    if end is None:
        return None
    try:
        at = struct.unpack_from(end + "I", data, 4)[0]
        tags = {}
        for i in range(struct.unpack_from(end + "H", data, at)[0]):
            tag, kind, count = struct.unpack_from(end + "HHI", data, at + 2 + 12 * i)
            size = {3: "H", 4: "I"}.get(kind)   # every tag needed here is a list of whole numbers
            if size is None:
                continue
            where = at + 2 + 12 * i + 8
            if struct.calcsize(size) * count > 4:
                where = struct.unpack_from(end + "I", data, where)[0]
            tags[tag] = struct.unpack_from(f"{end}{count}{size}", data, where)
        one = lambda tag, default=None: tags.get(tag, (default,))[0]
        w, h, bits, packed = one(256), one(257), one(258), one(259, 1)
        if one(339) != 3 or bits not in (16, 32) or one(277, 1) != 1 or packed not in (1, 8, 32946) or one(317, 1) != 1:
            return None
        if 324 in tags:
            tw, th, starts, sizes = one(322), one(323), tags[324], tags[325]
        else:
            tw, th, starts, sizes = w, min(one(278, h), h), tags[273], tags[279]
        out = array.array("f", bytes(4 * w * h))
        across = -(-w // tw)
        for n, (start, size) in enumerate(zip(starts, sizes)):
            x, y = n % across * tw, n // across * th
            if y >= h:
                break
            block = data[start:start + size]
            if packed != 1:
                block = zlib.decompress(block)
            rows = min(th, h - y)
            values = struct.unpack_from(f"{end}{tw * rows}{'e' if bits == 16 else 'f'}", block)
            wide = min(tw, w - x)
            for j in range(rows):
                # a saturated pixel can be stored as infinity: the top of the scale, as in GelScribe
                line = [v if math.isfinite(v) else 65535.0 for v in values[j * tw:j * tw + wide]]
                out[(y + j) * w + x:(y + j) * w + x + wide] = array.array("f", line)
    except (struct.error, zlib.error, KeyError, TypeError, ZeroDivisionError):
        return None
    return Image.frombytes("F", (w, h), out.tobytes(), "raw", "F;32NF")


def upright_tiff(data):
    """A TIFF with its orientation tag set to 1, and what the tag said. Some versions of Pillow turn the picture by the tag, and a
    project's positions are in the file's own rows and columns, turned only as the project says."""
    end = {b"II*\0": "<", b"MM\0*": ">"}.get(data[:4])
    if end is None:
        return data, None
    try:
        at = struct.unpack_from(end + "I", data, 4)[0]
        for i in range(struct.unpack_from(end + "H", data, at)[0]):
            entry = at + 2 + 12 * i
            if struct.unpack_from(end + "HH", data, entry) == (274, 3):
                data = bytearray(data)
                said = struct.unpack_from(end + "H", data, entry + 8)[0]
                struct.pack_into(end + "H", data, entry + 8, 1)
                return bytes(data), said
    except struct.error:
        pass
    return data, None


def opened(path, follow=False):
    """The image at `path`, a LI-COR raw scan included, or a one-line message. `follow`: turned as its orientation tag asks, which
    is how `gelscribe new` takes it into a project."""
    try:
        with open(path, "rb") as fh:
            data, tag = upright_tiff(fh.read())
        im = Image.open(io.BytesIO(data))
        im.load()
        tag = tag or im.getexif().get(274)
    except (UnidentifiedImageError, OSError, ValueError, SyntaxError) as e:
        im = float_tiff(path) if os.path.isfile(path) else None
        if im is None:
            sys.exit(f"can't open {path}: " + ("it isn't an image Pillow can read" if isinstance(e, UnidentifiedImageError) else str(e)))
    T = Image.Transpose
    turn = {2: T.FLIP_LEFT_RIGHT, 3: T.ROTATE_180, 4: T.FLIP_TOP_BOTTOM, 5: T.TRANSPOSE, 6: T.ROTATE_270, 7: T.TRANSVERSE,
            8: T.ROTATE_90}.get(tag)
    return im.transpose(turn) if follow and turn is not None else im


def gray8(im):
    """Anything Pillow opens, as 8-bit for looking at; 16-bit and float are stretched to their own range."""
    if im.mode in ("I;16", "I;16B", "I;16L", "I", "F"):
        im = im.convert("F") if im.mode != "F" else im
        lo, hi = im.getextrema()
        span = (hi - lo) or 1
        im = im.point(lambda v: (v - lo) * 255 / span).convert("L")
    return im.convert("RGB") if im.mode not in ("L", "RGB") else im


def shown(im, turn=0, flip="none", rotate=0.0):
    """GelScribe's order: quarter turns clockwise, then the mirror, then the rotation (degrees, counter-clockwise)."""
    if turn % 4:
        im = im.rotate(-90 * (turn % 4), expand=True)
    if flip in ("horizontal", "both"):
        im = ImageOps.mirror(im)
    if flip in ("vertical", "both"):
        im = ImageOps.flip(im)
    if abs(rotate) > 1e-6:
        im = im.rotate(rotate, resample=Image.BILINEAR, expand=False, fillcolor="white" if im.mode == "RGB" else 255)
    return im


def rounded(v):
    """Halves away from zero, as GelScribe rounds."""
    return math.copysign(math.floor(abs(v) + 0.5), v)


def crop_of(proj, size):
    """The crop of the gel with the lanes, in whole pixels inside its image."""
    w, h = size
    x0, y0, x1, y1 = proj.get("crop") or (0, 0, w, h)
    return max(0, math.floor(x0)), max(0, math.floor(y0)), min(w, math.ceil(x1)), min(h, math.ceil(y1))


def font(px):
    for name in ("Helvetica.ttc", "Arial.ttf", "DejaVuSans.ttf", "arial.ttf"):
        for base in ("/System/Library/Fonts", "/System/Library/Fonts/Supplemental", "/Library/Fonts",
                     "/usr/share/fonts/truetype/dejavu", os.path.expandvars(r"%WINDIR%\Fonts")):
            p = os.path.join(base, name)
            if os.path.exists(p):
                return ImageFont.truetype(p, px)
    return ImageFont.load_default()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("source")
    ap.add_argument("out")
    ap.add_argument("--step", type=int, default=50, help="a tick every STEP pixels, a number every 2*STEP")
    ap.add_argument("--region", help="X0,Y0,X1,Y1 in image pixels")
    ap.add_argument("--figure", type=int, default=1, help="figure N of a project with several figures")
    ap.add_argument("--gel", type=int, help="gel N, counted from the top (or the left); the gel with the lanes without it")
    ap.add_argument("--width", type=int, default=1800, help="width of the output picture")
    a = ap.parse_args()

    lines, ticks, names, shows = [], [], [], ""   # the marks of the gel shown, in its own pixels
    if os.path.isdir(a.source):
        name, index = "project.json", os.path.join(a.source, "figures.json")
        if os.path.isfile(index):   # several figures: the list names each one's file, in order
            with open(index, encoding="utf-8") as f:
                names = json.load(f)["figures"]
            if not 1 <= a.figure <= len(names):
                sys.exit(f"there is no figure {a.figure} (the project has {len(names)})")
            name = names[a.figure - 1]
        elif a.figure != 1:
            sys.exit(f"there is no figure {a.figure} (the project has 1)")
        with open(os.path.join(a.source, name), encoding="utf-8") as f:
            proj = json.load(f)
        strips = proj.get("strips") or []
        # top to bottom (or left to right): None is the gel with the lanes, k is strips[k - 1]
        order = list(range(1, len(strips) + 1))
        order.insert(min(max(proj.get("main_position", 0), 0), len(strips)), None)
        if a.gel is not None and not 1 <= a.gel <= len(order):
            sys.exit(f"there's no gel {a.gel}: the figure has {len(order)}")
        k = None if a.gel is None else order[a.gel - 1]

        def keeps(k):   # keep original pixels, which leaves the rotation out
            own = None if k is None else strips[k - 1].get("strict")
            return proj.get("strict", True) if own is None else own

        def picture(k):
            g = proj if k is None else strips[k - 1]
            return shown(gray8(opened(os.path.join(a.source, g["image"]))), g.get("turn", 0), g.get("flip", "none"),
                         0.0 if keeps(k) else g.get("rotate_deg", 0.0))

        im = picture(k)
        side = proj.get("arrangement") == "side_by_side"
        dividers = lambda lanes: (lanes or {}).get("dividers") or []
        if k is None:
            box = crop_of(proj, im.size)
            lines = [(d["x_top"], d["x_bottom"]) for d in dividers(proj.get("lanes"))]
        else:
            g = strips[k - 1]
            box = [g.get("left"), g.get("top"), g.get("right"), g.get("bottom")]
            if side:   # its own lanes, in its own pixels
                lines = [(d["x_top"], d["x_bottom"]) for d in dividers(g.get("lanes"))]
            else:      # the lanes of the gel that has them, straight down this gel, where it was lined up
                main = picture(None)
                c = crop_of(proj, main.size)
                shift, scale = (rounded(g.get("shift", 0)), 1) if keeps(k) else (g.get("shift", 0), g.get("scale", 1))
                shift -= scale * rounded(proj.get("main_shift", 0))
                for d in dividers(proj.get("lanes")):
                    x = scale * (d["x_top"] + (d["x_bottom"] - d["x_top"]) * c[1] / main.height) + shift
                    lines.append((x, x))
                # a side with no crop of its own follows the crop of the gel with the lanes
                box[0] = scale * c[0] + shift if box[0] is None else box[0]
                box[2] = scale * c[2] + shift if box[2] is None else box[2]
            whole = (0, 0, im.width, im.height)
            box = [w if v is None else v for v, w in zip(box, whole)]
        ticks = [b for b in (proj.get("ladder") or {}).get("bands", []) if (b.get("strip") or None) == k]
        names = [n for n in proj.get("annotations", []) if (n.get("strip") or None) == k]
        if strips:
            shows = f"gel {order.index(k) + 1} ({(proj if k is None else strips[k - 1])['image']}), "
    else:
        im = gray8(opened(a.source, follow=True))
        box = [0, 0, im.width, im.height]
    if a.region:
        box = [float(v) for v in a.region.split(",")]
        if len(box) != 4:
            sys.exit("--region wants X0,Y0,X1,Y1")
    x0, y0, x1, y1 = (int(round(v)) for v in box)
    x0, y0, x1, y1 = max(0, x0), max(0, y0), min(im.width, x1), min(im.height, y1)
    if x1 <= x0 or y1 <= y0:
        sys.exit("the region is outside the image")

    full = im.height
    im = ImageOps.autocontrast(im.crop((x0, y0, x1, y1)).convert("RGB"), cutoff=0.5)
    s = min(1.0, a.width / im.width)
    pad = 70
    out = Image.new("RGB", (int(im.width * s) + pad, int(im.height * s) + 2 * pad), "white")
    out.paste(im.resize((int(im.width * s), int(im.height * s))), (pad, pad))
    d = ImageDraw.Draw(out)
    f = font(22)
    X = lambda x: pad + (x - x0) * s
    Y = lambda y: pad + (y - y0) * s

    for top, bottom in lines:   # given at the image's top and bottom rows, which a crop leaves out
        at = lambda y: top + (bottom - top) * y / full
        d.line([(X(at(y0)), Y(y0)), (X(at(y1)), Y(y1))], fill=(0, 200, 0), width=2)
    for b in ticks:
        d.line([(pad, Y(b["y"])), (pad + 40, Y(b["y"]))], fill=(0, 170, 220), width=3)
        d.text((pad + 44, Y(b["y"]) - 11), str(b.get("size") or "?"), fill=(0, 140, 200), font=f)
    for n in names:
        d.line([(out.width - 40, Y(n["y"])), (out.width, Y(n["y"]))], fill=(220, 0, 200), width=3)

    # faint grid lines with their numbers on the picture itself, so a position is read where it is, not counted
    # from the edge (reading off the edges by eye drifts by tens of pixels)
    grid = Image.new("RGBA", out.size, (0, 0, 0, 0))
    gd = ImageDraw.Draw(grid)
    small = font(16)
    for x in range((x0 // (2 * a.step) + 1) * 2 * a.step, x1, 2 * a.step):
        gd.line([(X(x), pad), (X(x), out.height - pad)], fill=(255, 120, 0, 110), width=1)
    for y in range((y0 // (2 * a.step) + 1) * 2 * a.step, y1, 2 * a.step):
        gd.line([(pad, Y(y)), (out.width, Y(y))], fill=(255, 120, 0, 110), width=1)
        for x in range((x0 // (4 * a.step) + 1) * 4 * a.step, x1, 4 * a.step):
            gd.text((X(x) + 3, Y(y) + 2), f"{x},{y}", fill=(230, 90, 0, 200), font=small)
    out = Image.alpha_composite(out.convert("RGBA"), grid).convert("RGB")
    d = ImageDraw.Draw(out)

    first = (x0 // a.step + 1) * a.step
    for x in range(first, x1, a.step):
        big = x % (2 * a.step) == 0
        for yy in (pad, out.height - pad):
            d.line([(X(x), yy - (18 if big else 9)), (X(x), yy)], fill="black", width=2)
        if big:
            d.text((X(x), pad - 22), str(x), fill="black", font=f, anchor="ms")
            d.text((X(x), out.height - pad + 26), str(x), fill="black", font=f, anchor="ms")
    for y in range((y0 // a.step + 1) * a.step, y1, a.step):
        big = y % (2 * a.step) == 0
        d.line([(pad - (18 if big else 9), Y(y)), (pad, Y(y))], fill="black", width=2)
        if big:
            d.text((pad - 22, Y(y)), str(y), fill="black", font=f, anchor="rm")
    out.save(a.out)
    print(f"{a.out}: {shows}image x {x0}-{x1}, y {y0}-{y1}, shown at {s:.2f}x")


if __name__ == "__main__":
    main()
