"""Opening a LI-COR Image Studio export zip directly: the reader, the project made from it, `gelscribe new SCAN.zip`, and the app's
offer of the second channel from the zip. The same cases as the Mac tests; every zip and image here is made in code."""
import hashlib
import io
import os
import struct
import zipfile
from pathlib import Path

import numpy as np
import pytest
from PySide6.QtCore import QThreadPool
from PySide6.QtWidgets import QApplication

QApplication.instance() or QApplication([])   # before anything draws

from test_app import app, close, settle, show   # noqa: F401 (fixtures)
from test_float_counts import float_tiff

from gelscribe import cli
from gelscribe.app import dialogs
from gelscribe.app.main import Controller
from gelscribe.app.workspace import Workspace
from gelscribe.core import licor_zip
from gelscribe.core.licor_zip import LicorZipError, is_zip_data, read_licor_zip
from gelscribe.core.overlay import OverlayError
from gelscribe.core.package import GelPackage

#: when set, the zips the reader cases build are also saved in this folder, one file per case, so the Mac reader can be
#: checked against the same files
SAVED = os.environ.get("GELSCRIBE_TEST_ZIPS")

UNREADABLE = "The zip file could not be read."
NO_SCAN = "This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF."


def several(names: str) -> str:
    return f"This zip holds several scans ({names}). Unzip it and open the scan you want."


def raw(top: int, w: int = 48, h: int = 32) -> bytes:
    """A LI-COR-style float TIFF of whole-number counts."""
    yy, xx = np.mgrid[0:h, 0:w]
    return float_tiff(3 + (xx * 7 + yy * 5) % top)


R700, R800 = raw(2000), raw(900)


def build(entries, method=zipfile.ZIP_DEFLATED, comment: bytes = b"") -> bytes:
    """A zip of (name, bytes) entries, all deflated or all stored."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", method) as z:
        for name, data in entries:
            z.writestr(name, data)
        z.comment = comment
    return buf.getvalue()


def save(case: str, data: bytes) -> bytes:
    if SAVED:
        folder = Path(SAVED)
        folder.mkdir(parents=True, exist_ok=True)
        (folder / f"{case}.zip").write_bytes(data)
    return data


def scan_files(name="Blot", folder="Blot/"):
    return [(f"{folder}{name}_700.TIF", R700), (f"{folder}{name}_800.TIF", R800), (f"{folder}{name}_acq.txt", b"acquisition"),
            (f"{folder}{name}_scanner.log", b"log"), (f"{folder}{name}_TH.jpg", b"\xff\xd8thumb")]


def set_flags(data: bytes, bit: int) -> bytes:
    """Every entry's general purpose flags with bit set, in the local and the central headers (an encrypted entry)."""
    b = bytearray(data)
    for sig, at in ((b"PK\x03\x04", 6), (b"PK\x01\x02", 8)):
        i = b.find(sig)
        while i >= 0:
            b[i + at] |= bit
            i = b.find(sig, i + 4)
    return bytes(b)


# ---------------------------------------------------------------------------------------------------- the reader


def test_a_folder_zip_gives_both_channels_exactly(tmp_path):
    for case, method in (("deflated_folder", zipfile.ZIP_DEFLATED), ("stored_folder", zipfile.ZIP_STORED)):
        data = save(case, build(scan_files(), method))
        s = read_licor_zip(data, "Blot.zip")
        assert (s.scan, s.zip_name) == ("Blot", "Blot.zip")
        assert s.c700 == ("Blot_700.TIF", R700) and s.c800 == ("Blot_800.TIF", R800)


def test_a_zip_without_a_folder_and_with_other_cases_and_slashes():
    save("no_folder", build([("Run_700.TIF", R700), ("Run_800.TIF", R800)]))
    s = read_licor_zip(build([("Run_700.TIF", R700), ("Run_800.TIF", R800)]), "x.zip")
    assert s.scan == "Run" and s.c700[0] == "Run_700.TIF"
    s = read_licor_zip(save("lower_case_and_tiff", build([("a/b/scan 1_700.tiff", R700), ("a/b/SCAN 1_800.TIF", R800)])), "x.zip")
    assert s.scan == "scan 1" and s.c700[0] == "scan 1_700.tiff" and s.c800[0] == "SCAN 1_800.TIF"   # the 700's spelling names it
    s = read_licor_zip(build([("only_800.tif", R800)]), "x.zip")   # the 800's spelling when there is no 700
    assert s.scan == "only" and s.c700 is None
    # a Windows zip: backslashes
    s = read_licor_zip(save("backslash_names", build([("Blot\\Blot_700.TIF", R700), ("Blot\\Blot_800.TIF", R800)])), "x.zip")
    assert s.c700[0] == "Blot_700.TIF" and s.c800[0] == "Blot_800.TIF"
    assert is_zip_data(b"PK\x03\x04x") and is_zip_data(b"PK\x05\x06") and not is_zip_data(b"II*\x00")


def test_macos_debris_is_skipped_and_other_files_are_never_read():
    debris = [("__MACOSX/Blot/._Blot_700.TIF", b"junk"), ("__MACOSX/Blot/Blot_700.TIF", b"junk"), ("Blot/._Blot_800.TIF", b"junk"),
              (".DS_Store", b"x"), ("Blot/", b"")]
    data = save("macosx_and_dot_underscore", build(scan_files() + debris))
    s = read_licor_zip(data, "x.zip")
    assert s.scan == "Blot" and s.c700[1] == R700 and s.c800[1] == R800
    # a zip with only debris has no scan
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(build([("__MACOSX/A_700.TIF", b"j"), ("._A_800.TIF", b"j")]), "x.zip")
    assert str(e.value) == NO_SCAN


def test_one_channel_and_no_channel_and_the_names_that_are_not_channels():
    s = read_licor_zip(save("only_800", build([("S/S_800.TIF", R800), ("S/S_acq.txt", b"x")])), "x.zip")
    assert s.c700 is None and s.c800[0] == "S_800.TIF"
    s = read_licor_zip(build([("S_700.TIF", R700)]), "x.zip")
    assert s.c800 is None and s.c700[0] == "S_700.TIF"
    for case, names in (("no_scan", ["S_acq.txt", "S_TH.jpg"]), ("not_channels", ["_700.TIF", "S_7000.TIF", "S_700.png", "S_700.TIF.bak", "S700.TIF"])):
        with pytest.raises(LicorZipError) as e:
            read_licor_zip(save(case, build([(n, b"x") for n in names])), "x.zip")
        assert str(e.value) == NO_SCAN
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(build([]), "x.zip")
    assert str(e.value) == NO_SCAN


def test_several_scans_are_listed_sorted_ignoring_case_and_a_repeated_channel_counts_as_several():
    two = build([("b_700.TIF", R700), ("A_800.TIF", R800), ("C_700.TIF", R700), ("a_700.TIF", R700)])
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("two_scans", two), "x.zip")
    assert str(e.value) == several("a, b, C")   # a_700 names the scan "a", sorted among b and C without regard to case
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("same_channel_twice", build([("A/Run_700.TIF", R700), ("B/Run_700.TIF", R700), ("Run_800.TIF", R800)])), "x.zip")
    assert str(e.value) == several("Run")
    with pytest.raises(LicorZipError) as e:   # the same scan in two letter cases is still one scan
        read_licor_zip(build([("RUN_700.TIF", R700), ("run_700.tif", R700)]), "x.zip")
    assert str(e.value) == several("RUN")


def test_zips_that_cannot_be_read_are_refused():
    good = build(scan_files(), zipfile.ZIP_STORED)
    for case, data in (("not_a_zip", b"this is not a zip file at all"), ("truncated", good[:len(good) // 2]), ("empty_bytes", b"")):
        with pytest.raises(LicorZipError) as e:
            read_licor_zip(save(case, data), "x.zip")
        assert str(e.value) == UNREADABLE, case
    # an encrypted entry (the flag, as a password-protected zip sets it)
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("encrypted", set_flags(good, 1)), "x.zip")
    assert str(e.value) == UNREADABLE
    # another compression method than stored and deflate (bzip2 here)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_BZIP2) as z:
        z.writestr("S_700.TIF", R700)
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("bzip2", buf.getvalue()), "x.zip")
    assert str(e.value) == UNREADABLE
    # a CRC that does not match, in a stored entry and in a deflated one
    stored = bytearray(good)
    at = stored.find(R700[:64]) + 20
    stored[at] ^= 0xFF
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("crc_mismatch_stored", bytes(stored)), "x.zip")
    assert str(e.value) == UNREADABLE
    deflated = bytearray(build([("S_700.TIF", R700)]))
    i = deflated.find(b"PK\x01\x02") + 16   # the central header's CRC
    deflated[i] ^= 0xFF
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("crc_mismatch_deflated", bytes(deflated)), "x.zip")
    assert str(e.value) == UNREADABLE


def test_zip64_is_refused_and_an_ordinary_zip_is_not():
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED, allowZip64=True) as z:
        with z.open("S_700.TIF", "w", force_zip64=True) as f:
            f.write(R700)
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("zip64_forced", buf.getvalue()), "x.zip")
    assert str(e.value) == UNREADABLE
    plain = build(scan_files(), zipfile.ZIP_STORED, comment=b"allowZip64 is the default")
    assert read_licor_zip(plain, "x.zip").scan == "Blot"
    # a ZIP64 end-of-directory locator in front of the end record
    end = plain.rfind(b"PK\x05\x06")
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("zip64_locator", plain[:end] + b"PK\x06\x07" + bytes(16) + plain[end:]), "x.zip")
    assert str(e.value) == UNREADABLE
    # a saturated entry count in the end record
    b = bytearray(plain)
    b[end + 10:end + 12] = b"\xff\xff"
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(bytes(b), "x.zip")
    assert str(e.value) == UNREADABLE


def test_an_entry_over_a_gibibyte_is_refused_whatever_its_header_says(monkeypatch):
    data = build([("S_700.TIF", b"x" * 300)], zipfile.ZIP_STORED)
    b = bytearray(data)
    i = b.find(b"PK\x01\x02")
    b[i + 24:i + 28] = struct.pack("<I", (1 << 30) + 1)   # the header claims 1 GiB and a byte
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(save("entry_over_1gib_header", bytes(b)), "x.zip")
    assert str(e.value) == UNREADABLE
    assert licor_zip.MAX_ENTRY == 1 << 30
    monkeypatch.setattr(licor_zip, "MAX_ENTRY", 100)   # the cap on reading, with a header that understates (zlib bomb shape)
    with pytest.raises(LicorZipError) as e:
        read_licor_zip(build([("S_700.TIF", bytes(5000))]), "x.zip")
    assert str(e.value) == UNREADABLE


def test_a_long_comment_is_fine():
    data = save("long_comment", build(scan_files(), comment=b"c" * 60000))
    assert read_licor_zip(data, "x.zip").scan == "Blot"


def test_nothing_is_written_to_disk(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    read_licor_zip(build(scan_files() + [("../../notes.txt", b"x")]), "x.zip")   # a path in a name is only ever its base name
    read_licor_zip(build(scan_files()), "x.zip")
    assert list(tmp_path.iterdir()) == []


# ---------------------------------------------------------------------------------------------------- the project


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def test_a_project_from_a_zip_stores_the_entries_bytes():
    data = build(scan_files())
    both = GelPackage.create_from_licor_zip(data, "Blot.zip")
    p = both.project
    assert p.image == "Blot_700.TIF" and both.image_data == R700 and p.image_sha256 == sha(R700)
    assert [s.image for s in p.strips] == ["Blot_800.TIF", "Blot_700+800.tif"]
    assert both.strip_images["Blot_800.TIF"] == R800 and p.strips[0].image_sha256 == sha(R800)
    assert p.strips[0].shift == 0 and p.strips[0].scale == 1 and not p.strips[0].strict
    o = p.strips[1].overlay
    assert (o.red, o.green) == ("Blot_700.TIF", "Blot_800.TIF") and o.red_sha256 == sha(R700) and o.green_sha256 == sha(R800)
    one = GelPackage.create_from_licor_zip(data, "Blot.zip", "700")
    assert one.image_data == R700 and not one.project.strips
    eight = GelPackage.create_from_licor_zip(data, "Blot.zip", "800")
    assert eight.project.image == "Blot_800.TIF" and eight.image_data == R800 and eight.project.image_sha256 == sha(R800)
    only = GelPackage.create_from_licor_zip(build([("S_800.TIF", R800)]), "S.zip")   # both, but only one is there
    assert only.project.image == "S_800.TIF" and not only.project.strips
    with pytest.raises(LicorZipError) as e:
        GelPackage.create_from_licor_zip(build([("S_800.TIF", R800)]), "S.zip", "700")
    assert str(e.value) == "This zip has no 700 channel."
    with pytest.raises(LicorZipError) as e:
        GelPackage.create_from_licor_zip(build([("S_700.TIF", R700)]), "S.zip", "800")
    assert str(e.value) == "This zip has no 800 channel."


def test_a_size_mismatch_makes_no_project():
    data = build([("S_700.TIF", R700), ("S_800.TIF", raw(900, 40, 32))])
    with pytest.raises(OverlayError):
        GelPackage.create_from_licor_zip(data, "S.zip")
    assert GelPackage.create_from_licor_zip(data, "S.zip", "700").project.image == "S_700.TIF"   # one channel still opens
    with pytest.raises(LicorZipError):
        GelPackage.create_from_licor_zip(b"nope", "S.zip")


def test_create_from_takes_a_zip_only_when_asked(tmp_path):
    z = tmp_path / "S.bin"   # a zip by its bytes, not its name
    z.write_bytes(build(scan_files()))
    assert GelPackage.create_from(z, licor=True).project.image == "Blot_700.TIF"
    with pytest.raises(Exception):
        GelPackage.create_from(z)


# ---------------------------------------------------------------------------------------------------- the command line


def run(capsys, *args):
    code = cli.main([str(a) for a in args])
    out, err = capsys.readouterr()
    return code, out, err


@pytest.fixture
def zips(tmp_path):
    def make(name, entries):
        p = tmp_path / name
        p.write_bytes(build(entries))
        return p
    return make


def test_new_from_a_zip_makes_both_channels_and_the_overlay(zips, tmp_path, capsys):
    z = zips("Blot.zip", scan_files())
    code, out, err = run(capsys, "new", z)
    dest = tmp_path / "Blot.gelscribe"
    assert code == 0 and out.strip() == str(dest)
    assert err == ("gel 1: Blot_700.TIF\ngel 2: Blot_800.TIF\n"
                   "gel 3: Blot_700+800.tif, gel 1 in red and gel 2 in green\n")   # as the Mac tool prints it
    p = GelPackage.read(dest)
    assert p.image_data == R700 and (dest / "Blot_800.TIF").read_bytes() == R800 and len(p.project.strips) == 2
    assert run(capsys, "verify", dest)[0] == 0
    # -o, and a zip by its bytes under another name
    odd = tmp_path / "scan.dat"
    odd.write_bytes(z.read_bytes())
    code, out, _ = run(capsys, "new", odd, "-o", tmp_path / "out.gelscribe")
    assert code == 0 and (tmp_path / "out.gelscribe" / "project.json").is_file()


def test_new_channels(zips, tmp_path, capsys):
    z = zips("S.zip", scan_files("S", ""))
    code, out, err = run(capsys, "new", z, "--channels", "700", "-o", tmp_path / "a.gelscribe")
    assert code == 0 and err == "gel 1: S_700.TIF\n" and not GelPackage.read(tmp_path / "a.gelscribe").project.strips
    assert GelPackage.read(tmp_path / "a.gelscribe").project.image == "S_700.TIF"
    code, out, err = run(capsys, "new", z, "--channels", "800", "-o", tmp_path / "b.gelscribe")
    assert code == 0 and GelPackage.read(tmp_path / "b.gelscribe").project.image == "S_800.TIF"
    code, out, err = run(capsys, "new", z, "--channels", "both", "-o", tmp_path / "c.gelscribe")
    assert code == 0 and len(GelPackage.read(tmp_path / "c.gelscribe").project.strips) == 2
    code, out, err = run(capsys, "new", z, "--channels", "BOTH", "-o", tmp_path / "d.gelscribe")   # any case, as on the Mac
    assert code == 0 and len(GelPackage.read(tmp_path / "d.gelscribe").project.strips) == 2


def test_new_says_when_only_one_channel_is_there_and_refuses_what_is_missing(zips, tmp_path, capsys):
    z = zips("O.zip", [("O_800.TIF", R800)])
    code, out, err = run(capsys, "new", z)
    assert code == 0 and err == "gel 1: O_800.TIF\nOnly the 800 channel is in the zip.\n" and out.strip() == str(tmp_path / "O.gelscribe")
    z7 = zips("P.zip", [("P_700.TIF", R700)])
    assert run(capsys, "new", z7)[2] == "gel 1: P_700.TIF\nOnly the 700 channel is in the zip.\n"
    code, out, err = run(capsys, "new", z, "--channels", "700", "-o", tmp_path / "x.gelscribe")
    assert code == 1 and err == "gelscribe: This zip has no 700 channel.\n" and not (tmp_path / "x.gelscribe").exists()
    code, out, err = run(capsys, "new", z7, "--channels", "800", "-o", tmp_path / "x.gelscribe")
    assert code == 1 and err == "gelscribe: This zip has no 800 channel.\n" and not (tmp_path / "x.gelscribe").exists()


def test_new_from_a_zip_fails_with_nothing_written(zips, tmp_path, capsys):
    def nothing_new(*keep):
        assert sorted(f.name for f in tmp_path.iterdir()) == sorted(keep)
    bad = tmp_path / "bad.zip"
    bad.write_bytes(b"PK\x03\x04 and then rubbish")
    code, out, err = run(capsys, "new", bad)
    assert (code, out, err) == (1, "", f"gelscribe: {UNREADABLE}\n")
    none = zips("none.zip", [("readme.txt", b"x")])
    assert run(capsys, "new", none)[2] == f"gelscribe: {NO_SCAN}\n"
    many = zips("many.zip", [("B_700.TIF", R700), ("a_800.TIF", R800)])
    code, out, err = run(capsys, "new", many)
    assert code == 1 and err == f"gelscribe: {several('a, B')}\n"
    mismatch = zips("mm.zip", [("S_700.TIF", R700), ("S_800.TIF", raw(900, 40, 32))])
    code, out, err = run(capsys, "new", mismatch)
    assert code == 1 and out == "" and "same size" in err
    nothing_new("bad.zip", "none.zip", "many.zip", "mm.zip")
    # an output that is already there is left alone
    z = zips("S.zip", scan_files("S", ""))
    (tmp_path / "S.gelscribe").mkdir()
    (tmp_path / "S.gelscribe" / "keep.txt").write_text("keep")
    code, _, err = run(capsys, "new", z)
    assert code == 1 and "already exists" in err and [f.name for f in (tmp_path / "S.gelscribe").iterdir()] == ["keep.txt"]


def test_new_channels_options_are_checked(zips, tmp_path, capsys):
    z = zips("S.zip", scan_files("S", ""))
    for bad in ("red", "", "700,800"):
        code, out, err = run(capsys, "new", z, "--channels", bad)
        assert code == 1 and err == "gelscribe: --channels must be both, 700 or 800.\n", bad
    img = tmp_path / "plain.tif"
    img.write_bytes(R700)
    for value in ("both", "700"):
        code, out, err = run(capsys, "new", img, "--channels", value)
        assert code == 1 and err == "gelscribe: --channels is only for a LI-COR zip.\n"
    assert not (tmp_path / "plain.gelscribe").exists() and not (tmp_path / "S.gelscribe").exists()
    assert run(capsys, "new", img)[0] == 0   # an image without the option is as before
    assert "[--channels both|700|800]" in run(capsys, "help")[1]


def test_add_gel_still_refuses_a_zip(zips, tmp_path, capsys):
    base = tmp_path / "a.gelscribe"
    assert run(capsys, "new", zips("S.zip", [("S_700.TIF", R700)]), "-o", base)[0] == 0
    code, _, err = run(capsys, "edit", base, "--add-gel", zips("T.zip", scan_files("T", "")))
    assert code == 1


# ---------------------------------------------------------------------------------------------------- the app


def opened_zip(path: Path) -> Workspace:
    """The workspace of a new project made from the zip, after the look for the 800 channel has had time."""
    ws = Workspace(GelPackage.create_from(path, licor=True))
    ws.look_for_second_channel(path)
    QThreadPool.globalInstance().waitForDone()
    settle()
    return ws


def test_a_zip_offers_its_800_channel_and_add_both_adds_it_and_the_overlay(app, tmp_path):
    z = tmp_path / "Blot.zip"
    z.write_bytes(build(scan_files()))
    ws = opened_zip(z)
    offer = ws.second_channel_offer
    assert ws.project.image == "Blot_700.TIF" and not ws.project.strips
    assert offer is not None and offer.name == "Blot_800.TIF" and offer.data == R800 and offer.this_is_red
    ws.add_second_channel()
    p = ws.project
    assert ws.problem is None and [s.image for s in p.strips] == ["Blot_800.TIF", "Blot_700+800.tif"] and ws.active_strip == 2
    assert p.strips[0].shift == 0 and p.strips[0].scale == 1 and ws.align_note is None
    assert ws.undo.count() == 1 and ws.undo.undoText() == "Add Overlay"
    ws.undo.undo()
    assert not ws.project.strips


def test_a_zip_offers_nothing_for_another_size_one_channel_or_an_800_only_zip(app, tmp_path):
    for name, entries in (("mismatch", [("S_700.TIF", R700), ("S_800.TIF", raw(900, 40, 32))]), ("only700", [("S_700.TIF", R700)]),
                          ("only800", [("S_800.TIF", R800)]), ("notgray", [("S_700.TIF", R700), ("S_800.TIF", b"not an image")])):
        z = tmp_path / f"{name}.zip"
        z.write_bytes(build(entries))
        ws = opened_zip(z)
        assert ws.second_channel_offer is None, name
        assert ws.project.image == ("S_800.TIF" if name == "only800" else "S_700.TIF")


def test_the_window_asks_the_same_question_for_a_zip_and_a_bad_zip_is_told(app, tmp_path, monkeypatch):
    asked, warned = [], []
    monkeypatch.setattr(dialogs, "ask", lambda parent, title, message="", buttons=("OK",), **kw: (asked.append((title, message, buttons)), "Add Both")[1])
    monkeypatch.setattr(dialogs, "warn", lambda parent, text, title="GelScribe": warned.append(text))
    z = tmp_path / "Blot.zip"
    z.write_bytes(build(scan_files()))
    ctl = Controller(app)
    ctl.open_path(z)
    QThreadPool.globalInstance().waitForDone()
    settle()
    w = ctl.windows[-1]
    try:
        assert asked == [("Add the second channel?", "This scan has a second channel, Blot_800.TIF. Add it and a color overlay?",
                          ("Add Both", "Not Now"))]
        assert len(w.ws.project.strips) == 2 and w.ws.project.image == "Blot_700.TIF"
    finally:
        close(w)
    # into the empty window (a drop or Open on it)
    empty = ctl.new_window()
    empty.adopt_images([z])
    QThreadPool.globalInstance().waitForDone()
    settle()
    try:
        assert empty.ws.project.image == "Blot_700.TIF" and len(empty.ws.project.strips) == 2
    finally:
        close(empty)
    # a zip dropped with other files is not stacked as a gel: each opens as its own project
    png = tmp_path / "g.tif"
    png.write_bytes(R800)
    empty = ctl.new_window()
    empty.adopt_images([png, z])
    QThreadPool.globalInstance().waitForDone()
    settle()
    try:
        assert empty.ws.project.image == "g.tif" and not empty.ws.project.strips
        assert sorted(x.ws.project.image for x in ctl.windows if x.ws.has_image) == ["Blot_700.TIF", "g.tif"]
    finally:
        for x in list(ctl.windows):
            close(x)
    bad = tmp_path / "bad.zip"
    bad.write_bytes(b"PK\x03\x04 rubbish")
    ctl.open_path(bad)
    assert warned == [f"bad.zip could not be opened.\n\n{UNREADABLE}"]
    empty = ctl.new_window()
    empty.adopt_images([bad])
    try:
        assert warned[-1] == f"bad.zip could not be opened.\n\n{UNREADABLE}" and not empty.ws.has_image
    finally:
        close(empty)
    for w in list(ctl.windows):
        close(w)
