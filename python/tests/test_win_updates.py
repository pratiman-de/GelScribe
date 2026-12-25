"""The updater of an installed copy on Windows: what GelScribe tells WinSparkle and answers it, with a stand-in for the DLL, and the
files a release and a trial of an update are made of."""
import base64
import sys
import threading
import time
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest
from PySide6.QtWidgets import QApplication

from gelscribe import __version__
from gelscribe.app import win_updates
from gelscribe.core import updates

BUILD = Path(__file__).resolve().parents[1] / "build"
sys.path.insert(0, str(BUILD))
import try_update  # noqa: E402
import windows_feed  # noqa: E402

KEY = base64.b64encode(bytes(range(32))).decode()
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


class Function:
    def __init__(self, calls, name):
        self.calls, self.name = calls, name

    def __call__(self, *args):
        self.calls.append((self.name, args))
        return 1


class FakeDll:
    """Takes any call, and keeps the callbacks."""
    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        f = Function(self.calls, name)
        setattr(self, name, f)
        return f

    def args(self, name):
        return [a for n, a in self.calls if n == "win_sparkle_" + name]

    def callback(self, name):
        return self.args(f"set_{name}_callback")[0][0]


@pytest.fixture(scope="module")
def app():
    return QApplication.instance() or QApplication([])


def pump(until, timeout=5.0):
    end = time.time() + timeout
    while time.time() < end and not until():
        QApplication.processEvents()
        time.sleep(0.002)
    return until()


def from_another_thread(f):
    """Calls f the way WinSparkle calls back, while the app's event loop runs."""
    out = []
    t = threading.Thread(target=lambda: out.append(f()))
    t.start()
    assert pump(lambda: not t.is_alive())
    QApplication.processEvents()
    return out[0]


def test_what_winsparkle_is_told(app):
    dll = FakeDll()
    u = win_updates.WinUpdates(dll, KEY, lambda: True, lambda: None)
    assert dll.args("set_app_details") == [("GelScribe", "GelScribe", __version__)]
    assert dll.args("set_appcast_url") == [(updates.WINDOWS_FEED.encode(),)] and updates.WINDOWS_FEED.startswith("https://")
    assert dll.args("set_eddsa_public_key") == [(KEY.encode(),)]
    assert dll.args("set_automatic_check_for_updates") == [(0,)]   # GelScribe decides when
    assert dll.calls[-1][0] == "win_sparkle_init"                  # after everything is set
    u.check(manual=True)
    u.check(manual=False)
    u.stop()
    assert [n for n, _ in dll.calls[-3:]] == ["win_sparkle_check_update_with_ui", "win_sparkle_check_update_without_ui", "win_sparkle_cleanup"]


@pytest.mark.parametrize("saved", [True, False])
def test_it_only_closes_when_nothing_is_unsaved(app, saved):
    dll, asked_on = FakeDll(), []
    u = win_updates.WinUpdates(dll, KEY, lambda: asked_on.append(threading.current_thread()) or saved, lambda: None)
    assert from_another_thread(dll.callback("can_shutdown")) == int(saved)
    assert asked_on == [threading.main_thread()]   # windows and projects are looked at where they live
    del u


def test_a_busy_app_is_not_closed(app, monkeypatch):
    monkeypatch.setattr(win_updates, "ANSWER_SECONDS", 0.05)
    dll = FakeDll()
    u = win_updates.WinUpdates(dll, KEY, lambda: True, lambda: None)
    out = []
    t = threading.Thread(target=lambda: out.append(dll.callback("can_shutdown")()))
    t.start()
    t.join(5)   # the event loop doesn't run
    assert out == [0]
    QApplication.processEvents()
    del u


def test_closing_and_the_time_of_the_check(app):
    dll, closed = FakeDll(), []
    u = win_updates.WinUpdates(dll, KEY, lambda: True, lambda: closed.append(threading.current_thread()))
    answers = []
    u.answered.connect(lambda: answers.append(1))
    from_another_thread(dll.callback("shutdown_request"))
    assert pump(lambda: closed) and closed == [threading.main_thread()]
    from_another_thread(dll.callback("did_find_update"))
    from_another_thread(dll.callback("did_not_find_update"))
    assert pump(lambda: len(answers) == 2)


def test_the_controller_uses_it_when_there_is_one(app, monkeypatch, tmp_path):
    from PySide6.QtCore import QSettings
    from gelscribe.app.updates import UpdateController
    dll = FakeDll()
    monkeypatch.setattr(win_updates, "start", lambda can, close: win_updates.WinUpdates(dll, KEY, can, close))
    s = QSettings(str(tmp_path / "s.ini"), QSettings.Format.IniFormat)
    c = UpdateController(s, lambda: None, fetch=lambda v: pytest.fail("asked GitHub's list of releases too"))
    c.start(lambda: True, lambda: None)
    assert len(dll.args("check_update_without_ui")) == 1      # just installed: at once
    from_another_thread(dll.callback("did_not_find_update"))
    assert pump(lambda: c.last_check() is not None)
    assert not c.check() and c.check(manual=True)              # then once a day; the menu command always
    assert len(dll.args("check_update_without_ui")) == 1 and len(dll.args("check_update_with_ui")) == 1
    c.set_enabled(False)
    s.remove("lastUpdateCheck")
    assert not c.check()
    c.stop()
    c.stop()
    assert len(dll.args("cleanup")) == 1


def test_only_an_installed_copy_with_a_key_installs_updates(app, monkeypatch, tmp_path):
    assert win_updates.library() is None and win_updates.start(lambda: True, lambda: None) is None   # run from its source
    monkeypatch.setattr(sys, "platform", "win32")
    monkeypatch.setattr(sys, "frozen", True, raising=False)
    monkeypatch.setattr(sys, "_MEIPASS", str(tmp_path / "_internal"), raising=False)
    monkeypatch.setattr(sys, "executable", str(tmp_path / "GelScribe.exe"))
    (tmp_path / "_internal").mkdir()
    (tmp_path / "_internal" / "WinSparkle.dll").write_bytes(b"")
    assert win_updates.library() is None                       # unzipped
    (tmp_path / "unins000.exe").write_bytes(b"")
    assert win_updates.library() == tmp_path / "_internal" / "WinSparkle.dll"
    key = tmp_path / "key.txt"
    assert win_updates.public_key(key) is None
    key.write_text(KEY + "\n")
    assert win_updates.public_key(key) == KEY
    key.write_text("not a key")
    assert win_updates.public_key(key) is None


def test_the_list_of_releases():
    text = windows_feed.feed("1.2.3", "## New\n\n- **Bold** & <b>\n- [a](https://x.org/y)\n\nText `code`", "https://x.org/S.exe?a=1&b=2", "SIG==", 42)
    item = ET.fromstring(text.encode()).find("channel/item")
    e = item.find("enclosure")
    assert item.find(SPARKLE + "version").text == "1.2.3"
    assert e.get("url") == "https://x.org/S.exe?a=1&b=2" and e.get("length") == "42" and e.get(SPARKLE + "edSignature") == "SIG=="
    assert e.get(SPARKLE + "os") == "windows-x64" and "/UPDATE=1" in e.get(SPARKLE + "installerArguments")
    page = item.find("description").text
    assert "<h3>New</h3>\n<ul>\n<li><b>Bold</b> &amp; &lt;b&gt;</li>\n<li><a href=\"https://x.org/y\">a</a></li>\n</ul>\n<p>Text <code>code</code></p>" in page
    assert "{param:UPDATE|0}" in (BUILD / "GelScribe.iss").read_text()   # what opens GelScribe again
    assert windows_feed.version_of(BUILD.parent / "gelscribe") == __version__


def test_the_trials_signatures():
    """RFC 8032, 7.1, tests 1 and 3."""
    for seed, public, message, signature in (
            ("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60", "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
             "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"),
            ("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7", "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
             "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a")):
        assert tuple(b.hex() for b in try_update.sign(bytes.fromhex(seed), bytes.fromhex(message))) == (public, signature)


def test_the_trials_version(monkeypatch, tmp_path):
    monkeypatch.setattr(try_update, "TRIAL", tmp_path / "trial")
    before = windows_feed.version_of(BUILD.parent / "gelscribe")
    try_update.make_source(bytes(32))
    made = tmp_path / "trial" / "gelscribe"
    assert windows_feed.version_of(made) == "0.9.9" and updates.is_newer(before, "0.9.9")
    assert 'WINDOWS_FEED = "http://localhost:8417/appcast-windows.xml"' in (made / "core" / "updates.py").read_text()
    assert win_updates.public_key(made / "app" / "resources" / "update-key.txt") == base64.b64encode(bytes(32)).decode()
    assert (tmp_path / "trial" / "build" / "WinSparkle.dll").is_file() and (tmp_path / "trial" / "LICENSE").is_file()
    assert windows_feed.version_of(BUILD.parent / "gelscribe") == before   # the real one is left alone
    try_update.make_source()   # the one that looks on GitHub: only its version differs
    assert windows_feed.version_of(made) == "0.9.9"
    for name in ("core/updates.py", "app/resources/update-key.txt"):
        real = BUILD.parent / "gelscribe" / name
        assert not real.exists() or (made / name).read_bytes() == real.read_bytes()


def test_the_feed_names_a_missing_file_and_refuses_the_bare_app(tmp_path, capsys):
    notes, app = tmp_path / "notes.md", tmp_path / "GelScribe.exe"
    notes.write_text("- New", encoding="utf-8")
    app.write_bytes(b"MZ")
    assert windows_feed.main([str(notes), str(tmp_path / "GelScribe-Setup.exe")]) == 2
    assert "GelScribe-Setup.exe" in capsys.readouterr().err
    assert windows_feed.main([str(notes), str(app)]) == 2
    assert "isn't the installer" in capsys.readouterr().err
    assert not (tmp_path / "appcast-windows.xml").exists()
