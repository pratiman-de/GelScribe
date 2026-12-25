"""The Qt app: windows, canvas, inspector."""
import math

from PySide6.QtCore import QSettings


def settings() -> QSettings:
    """GelScribe's preferences: an .ini file (%APPDATA%\\GelScribe\\GelScribe.ini on Windows), not the registry."""
    return QSettings(QSettings.Format.IniFormat, QSettings.Scope.UserScope, "GelScribe", "GelScribe")


# Settings > General: the PNG/TIFF resolution new projects start with; nothing set (or 0) is native, gel pixels 1:1.
# Projects keep their own setting once made; this only fills it in for new ones.
DEFAULT_DPI_KEY = "defaultExportDPI"
DPI_PRESETS = (300.0, 600.0, 1200.0)


def default_export_dpi(s: QSettings = None) -> "float | None":
    """The default, or None for native."""
    try:
        v = float((s or settings()).value(DEFAULT_DPI_KEY, 0))
    except (TypeError, ValueError):
        return None
    return v if math.isfinite(v) and 1 <= v <= 10_000 else None


def with_default_dpi(pkg, s: QSettings = None):
    """A new project's package with the default resolution."""
    pkg.project.style.export_dpi = default_export_dpi(s)
    return pkg
