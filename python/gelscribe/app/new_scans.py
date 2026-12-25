"""Settings > General: what new gels start with. Read when a gel is made, never applied to projects there already are."""
from __future__ import annotations

from pathlib import Path

from ..core import ops
from ..core.package import GelPackage
from . import settings as app_settings, with_default_dpi

#: whether Add Both (and so a LI-COR zip opened in the app) also adds the color overlay of the two channels; on unless set
OVERLAY_KEY = "addOverlayWithSecondChannel"
#: whether a gel made from a LI-COR raw scan starts shown inverted (dark bands on light); off unless set
INVERT_KEY = "showNewScansInverted"
#: whether every gel of a figure gets adjusted pixels (Keep original pixels off) once it has more than one gel; off unless set
ADJUST_KEY = "adjustPixelsWithSeveralGels"

OVERLAY_TITLE = "Add a color overlay with the second channel"
OVERLAY_HELP = ("When a LI-COR scan's other channel is added (Add Both), also add the overlay of the two, 700 in red and 800 in green. "
                "Off, the other channel is added on its own, linked to the first.")
INVERT_TITLE = "Show new scans inverted (dark bands on light)"
INVERT_HELP = ("A gel made from a LI-COR raw scan, which opens as bright bands on dark, starts with Invert on. Projects you already have "
               "are left as they are. With Keep original pixels on, a gel is inverted on screen only; its export keeps the scanner's values.")
ADJUST_TITLE = "Adjusted pixels for every gel once a figure has more than one"
ADJUST_HELP = ("When a second gel joins a figure (Add Gel, Add Both, a LI-COR zip), Keep original pixels is turned off for all its gels, so "
               "they can be lined up, rotated and take brightness and contrast into exports. You can turn it back on for any gel.")


def _on(key: str, default: bool, s) -> bool:
    v = (s if s is not None else app_settings()).value(key, default)
    return v if isinstance(v, bool) else str(v).lower() in ("true", "1", "yes", "on")   # (an .ini file gives text back)


def adds_overlay(s=None) -> bool:
    return _on(OVERLAY_KEY, True, s)


def inverts(s=None) -> bool:
    return _on(INVERT_KEY, False, s)


def adjusts_several_gels(s=None) -> bool:
    return _on(ADJUST_KEY, False, s)


def new_package(path: Path, s=None, licor: bool = True) -> GelPackage:
    """A new project around an image file (or, with licor, a LI-COR zip's first channel) with the settings for new gels."""
    return with_default_dpi(GelPackage.create_from(Path(path), licor=licor, invert_raw=inverts(s)), s)


def adjusted(pkg: GelPackage, gels_before: int, s=None) -> GelPackage:
    """pkg with every gel's Keep original pixels off, when the setting is on and the figure goes from one gel (gels_before) to more. Done
    as the switch does it (ops.set_strict): a gel that was rotated and then set to keep its pixels turns again, and its dividers, ticks
    and names turn with it. Changes pkg's project in place."""
    p = pkg.project
    if not adjusts_several_gels(s) or gels_before >= 2 or not p.strips:
        return pkg

    def size(g):
        z = pkg.file_size(g)
        return None if z is None else (p if g is None else p.strip_project(g)).working_size(*z)
    gels = range(1, len(p.strips) + 1)
    main, strips = size(None), [size(k) for k in gels]
    for x in p.strips:
        if x.strict is None:
            x.strict = p.strict
    if main is None:   # its image can't be read: there is no picture to turn its marks with
        p.strict = False
    for g in [*gels, None]:
        ops.set_strict(p, False, *(main or (0, 0)), strips, g)
    return pkg


def add_button_title(overlay: bool) -> str:
    """The second-channel question's button."""
    return "Add Both" if overlay else "Add It"


def offer_message(name: str, overlay: bool) -> str:
    return f"This scan has a second channel, {name}. " + ("Add it and a color overlay?" if overlay else "Add it?")
