"""One gel of a figure on its own: what its own view shows, and what Export and Copy give while that gel is on view. The picture is the
gel's piece of the whole figure with the figure's labels (strips.StackGeometry.alone), so an export of it looks exactly as its view
does. What goes on the clipboard for GelScribe, and what the export note describes, is a one-gel project of that gel: its image as the
gel with the lanes, the lanes it uses in its own pixels, the figure's labels, title and style, and only its own ticks, names and boxes.
The same as the Mac app's (OneGel.swift)."""
from __future__ import annotations

import copy
from typing import Optional

from . import ops
from .image import ImageError
from .model import GelProject, LaneDivider, Lanes, PixelRect, clean_figure_name, sround
from .package import GelPackage


def _new_mark(m):
    """The mark, now on the only gel there is."""
    m = copy.copy(m)
    m.strip = None
    return m


def one_gel(p: GelProject, g: Optional[int], size: tuple[int, int], main_size: tuple[int, int]) -> GelProject:
    """Gel g (None = the gel with the lanes, k = strip k) as a project of its own. size: that gel's working image (after its turn);
    main_size: the gel with the lanes' (a stacked gel without columns of its own keeps those under its crop).

    - its image, fingerprint, turn, flip, rotation, brightness & contrast and Keep original pixels; its kept columns and rows as the crop;
    - its lanes in its own pixels: stacked, the lanes gel's dividers where the alignment puts them on it (straight down, as the figure
      draws them); side by side its own;
    - the figure's title, label rows (side by side only its own lanes' labels), style, ladder (its own ticks only, the unit label where
      it was placed on it) and export settings; its own band names and boxes. Single-label sizes stay with their labels."""
    q = p.copy()
    q.strips = []
    q.arrangement = "top_to_bottom"
    q.main_position = 0
    q.main_shift = 0
    q.own_ladder = False
    q.same_scan_as = None
    q.view_enhance = False
    q.figure_name = None
    if g is not None and 1 <= g <= len(p.strips):
        s = p.strips[g - 1]
        q.image, q.image_sha256, q.strict = s.image, s.image_sha256, p.is_strict(g)
        q.turn, q.flip, q.rotate_deg, q.display = s.turn, s.flip, s.rotate_deg, copy.deepcopy(s.display)
        left, right = p.kept_columns(g, size[0], main_size[0], main_size[1])
        top, bottom = s.used_rows(size[1])
        q.crop = PixelRect(left, top, right, bottom)
        if p.is_side_by_side:
            q.lanes = copy.deepcopy(s.lanes) if s.lanes is not None else Lanes()
        else:   # the lanes gel's lanes on this gel: straight down from its crop's top, through the alignment
            shift, scale = p.lane_alignment(g)
            c, h = p.effective_crop(*main_size), float(main_size[1])
            dot = float(sround(top + (bottom - top) * 0.14))
            q.lanes.dividers = [LaneDivider.vertical(scale * d.x_at(c.y0, h) + shift, dot) for d in p.lanes.dividers]
            q.lanes.centers = [scale * v + shift for v in p.lanes.centers]
            q.lanes.width = p.lanes.width * scale
    if p.is_side_by_side:   # the labels run across every gel: this gel keeps its own lanes' labels, numbered from 1
        r = p.lane_numbers(g)
        old = p.style.text_sizes
        sizes = {k: v for k, v in q.style.text_sizes.items() if not k.startswith(("lane.", "group."))}
        for ri, row in enumerate(p.rows):
            if row.type == "lanes":
                q.rows[ri].labels = [row.labels[n - 1] for n in r if n - 1 < len(row.labels)]
                for n in r:
                    if f"lane.{ri}.{n}" in old:
                        sizes[f"lane.{ri}.{n - r.start + 1}"] = old[f"lane.{ri}.{n}"]
            else:
                kept = []
                for gi, grp in enumerate(row.groups):
                    a, b = max(grp.first, r.start), min(grp.last, r.stop - 1)
                    if a > b:
                        continue
                    n = copy.deepcopy(grp)
                    n.lanes = [a - r.start + 1, b - r.start + 1]
                    if f"group.{ri}.{gi}" in old:
                        sizes[f"group.{ri}.{len(kept)}"] = old[f"group.{ri}.{gi}"]
                    kept.append(n)
                q.rows[ri].groups = kept
        q.style.text_sizes = sizes
    if q.ladder is not None:
        l = q.ladder
        l.bands = [_new_mark(b) for b in l.bands if b.strip == g]
        if p.is_side_by_side:   # its own lane of the same place
            slot = p.lane_slot(l.lane)
            l.lane = slot[1] if slot else 1
        if l.unit_strip != g or l.unit_y is None:
            l.unit_y = None
        l.unit_strip = None
    ops.remove_annotations(q, lambda a: a.strip != g)   # the names after a removed one keep their own sizes
    q.annotations = [_new_mark(a) for a in q.annotations]
    q.measure.boxes = [_new_mark(b) for b in q.measure.boxes if b.strip == g]
    return q


def one_gel_package(pkg: GelPackage, g: Optional[int], name: Optional[str] = None) -> GelPackage:
    """Gel g of this figure as a one-gel figure of its own (one_gel), its image exactly as stored, named name (the figure's name in the
    project it is pasted into; None: none). Raises ImageError when a gel's image needed for the sizes can't be read."""
    p = pkg.project

    def size(k: Optional[int]) -> tuple[int, int]:
        s = pkg.file_size(k)
        if s is None:
            image = p.image if k is None else p.strips[k - 1].image
            raise ImageError(f"Gel {p.position_of(k) + 1}'s image ({image}) can't be read.")
        return s if (p.turn if k is None else p.strips[k - 1].turn) % 2 == 0 else (s[1], s[0])
    main = size(None)
    q = one_gel(p, g, size(g), main)
    q.figure_name = clean_figure_name(name)
    out = GelPackage(q, pkg.image_data if g is None else pkg.strip_data(g))
    out.normalize()
    return out
