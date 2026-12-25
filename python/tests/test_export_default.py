"""Settings > General: the PNG/TIFF resolution new projects start with."""
from pathlib import Path

import pytest
from PySide6.QtWidgets import QApplication

from gelscribe.app import DEFAULT_DPI_KEY, default_export_dpi, settings, with_default_dpi
from gelscribe.core.package import GelPackage
from gelscribe.core.scheme import LabelScheme
from gelscribe.core.model import GelProject

BLOT = Path(__file__).resolve().parents[2] / "docs" / "example-blot.png"


@pytest.fixture
def ctl():
    from gelscribe.app.main import Controller
    c = Controller(QApplication.instance() or QApplication([]))
    settings().remove(DEFAULT_DPI_KEY)
    yield c
    settings().remove(DEFAULT_DPI_KEY)
    for w in list(c.windows):   # gone without the save prompt
        w.ws.dispose()
        c.closed(w)
        w.hide()
        w.deleteLater()


def test_native_unless_set(ctl):
    assert default_export_dpi() is None
    assert with_default_dpi(GelPackage.create_from(BLOT)).project.style.export_dpi is None
    for bad in (0, -5, 0.5, 20_000, "nan", "inf", "x"):
        settings().setValue(DEFAULT_DPI_KEY, bad)
        assert default_export_dpi() is None
    settings().setValue(DEFAULT_DPI_KEY, 450.0)
    assert default_export_dpi() == 450


def test_new_projects_take_the_default(ctl):
    settings().setValue(DEFAULT_DPI_KEY, 600.0)
    w = ctl.new_window()
    w.ws.adopt_image(BLOT)
    assert w.ws.project.style.export_dpi == 600
    nxt = w.ws.package_for_new_gel(BLOT)   # File > New Gel with These Labels
    assert nxt.project.style.export_dpi == 600
    p = with_default_dpi(GelPackage.create_from(BLOT)).project
    LabelScheme.of(GelProject(), False).apply(p, 100, 100)   # a pasted naming scheme leaves it alone
    assert p.style.export_dpi == 600


def test_settings_picker(ctl):
    from gelscribe.app.keys import SettingsDialog
    d = SettingsDialog()
    assert d.dpi_choice.currentData() == 0.0 and d.dpi_other.isHidden()
    d._dpi_chosen(d.dpi_choice.findData(1200.0))
    assert default_export_dpi() == 1200
    d._dpi_chosen(d.dpi_choice.count() - 1)   # Other
    assert not d.dpi_other.isHidden() and default_export_dpi() == 300
    d.dpi_other.setValue(450)
    assert default_export_dpi() == 450
    d._load_dpi()
    assert d.dpi_choice.currentIndex() == d.dpi_choice.count() - 1 and d.dpi_other.value() == 450
    d._dpi_chosen(0)
    assert default_export_dpi() is None and d.dpi_other.isHidden()
