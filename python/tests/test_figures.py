"""Several figures in one project: the files on disk, what an older version makes of them, shared images, names, writes that don't
finish, one figure on the clipboard, damaged files, and the command line. The same cases as the Mac tests."""
import hashlib
import json
import os
import plistlib
import shutil
import sys
from pathlib import Path

import pytest

from gelscribe.core import ops
from gelscribe.core.figures import FigureError, FigureSet, clip_data, read_clip, safe_file_name
from gelscribe.core.licor_zip import LicorScan
from gelscribe.core.model import GelProject
from gelscribe.core.package import GelPackage, ProjectError, image_names, is_reserved_name, name_key
from gelscribe.core.scheme import LabelScheme
from gelscribe.core.image import SourceImage
from kit import Bench, files, gel_png, make_zip, put, raw_scan, why


def image(seed, width=300, height=120) -> bytes:
    return gel_png(width, height, noise=seed)


def figure(name, seed, gels=1) -> GelPackage:
    """A one-figure package around `name` (made from `seed`), with `gels - 1` more gels."""
    pkg = GelPackage.create(image(seed), name)
    for k in range(2, gels + 1):
        pkg.add_strip(image(seed + k * 100), f"{Path(name).stem}-{k}.png")
    return pkg


def written(s: FigureSet) -> dict:
    """What a folder holds once s is written to it."""
    return {**s.json_files(), **{n: s.images[n] for n in s.used_image_names}}


def earlier_layout(s: FigureSet) -> dict:
    """The package as the builds before the layout without project.json wrote several figures: figure 1 in project.json, first in the
    list."""
    out = written(s)
    if s.count > 1:
        out["project.json"] = out.pop("figure-1.json")
        out["figures.json"] = json.dumps({"figures": ["project.json"] + [f"figure-{n}.json" for n in range(2, s.count + 1)]}).encode()
    return out


def older_version_opens(f: dict) -> bool:
    """0.1.2 needs project.json, and reads and saves nothing else."""
    return "project.json" in f


# ---------------------------------------------------------------------------------------------------- the files


def test_a_project_with_one_figure_is_written_and_read_exactly_as_before(tmp_path):
    pkg = figure("gel.png", 1, gels=2)
    pkg.project.title = "P1"
    old, new = tmp_path / "old.gelscribe", tmp_path / "new.gelscribe"
    pkg.write(old)
    s = FigureSet.read(old)
    assert s.count == 1 and s.figures[0] == pkg.project and s.figures[0].figure_name is None
    s.write(new)
    assert files(new) == files(old)   # the same files, byte for byte
    assert "figure_name" not in json.loads(files(new)["project.json"]) and "figures.json" not in files(new)


def test_two_and_three_figures_go_and_come_back(tmp_path):
    s = FigureSet.of(figure("gel.png", 1, gels=2))
    assert s.add_figure(figure("blot.png", 2)) == 2
    for count in (2, 3):
        if count == 3:
            assert s.add_figure(figure("third.png", 3, gels=2), "Sample X") == 3
        url = tmp_path / f"P{count}.gelscribe"
        s.write(url)
        assert FigureSet.read(url) == s
        names = [f"figure-{n}.json" for n in range(1, count + 1)]
        assert set(files(url)) == {"figures.json", *names} | s.used_image_names
        assert json.loads(files(url)["figures.json"]) == {"figures": names}
    assert s.names == ["gel", "blot", "Sample X"]   # named by the title (the file's name) until it has a name
    assert s.json_files()["figure-1.json"] == (s.figures[0].dumps() + "\n").encode()


def test_fewer_figures_take_their_old_files_away(tmp_path):
    s = FigureSet.of(figure("gel.png", 1))
    s.add_figure(figure("b.png", 2))
    s.add_figure(figure("c.png", 3))
    url = tmp_path / "P.gelscribe"
    s.write(url)
    s.remove_figure(3)
    s.write(url)
    assert "figure-3.json" not in files(url) and FigureSet.read(url) == s
    s.remove_figure(2)
    s.write(url)
    assert set(files(url)) == {"project.json", "gel.png", "b.png", "c.png"}   # images stay (the command line deletes them)
    assert files(url)["project.json"] == (s.figures[0].dumps() + "\n").encode()   # as a project that never had more
    assert FigureSet.read(url).count == 1


def test_an_older_version_refuses_several_figures(tmp_path):
    url = tmp_path / "P.gelscribe"
    s = FigureSet.of(figure("gel.png", 1))
    s.write(url)
    assert older_version_opens(files(url))
    s.add_figure(figure("only-in-2.png", 2))
    s.write(url)
    assert not older_version_opens(files(url))
    s.remove_figure(1)
    s.write(url)
    assert older_version_opens(files(url)) and not any(n.startswith("figure") for n in files(url))


def test_the_earlier_layout_opens_and_is_replaced(tmp_path):
    s = FigureSet.of(figure("gel.png", 1, gels=2))
    s.add_figure(figure("b.png", 2), "Second")
    s.add_figure(figure("c.png", 3))
    old = earlier_layout(s)
    for name in ("P.gelscribe", "Plain"):
        for n in (None, 1, 2, 3):   # any save, even one that changes nothing else
            url = tmp_path / f"{n}{name}"
            put(old, url)
            assert FigureSet.read(url) == s
            after = s.copy()
            if n:
                after.figures[n - 1].title = "edited"
            after.write(url)
            assert files(url) == written(after), (name, n)
            assert FigureSet.read(url) == after
    # a project.json next to a list that doesn't name it (0.1.2's `new` can put one there) is not one of the figures, and goes
    url = tmp_path / "Q.gelscribe"
    s.write(url)
    (url / "project.json").write_text(GelProject(image="b.png").dumps())
    assert FigureSet.read(url) == s
    s.write(url)
    assert files(url) == written(s)


def test_figure_one_alone(tmp_path):
    """Code that wants one figure of a project gets the first, and can't write it back over the others."""
    s = FigureSet.of(figure("gel.png", 1))
    s.add_figure(figure("b.png", 2))
    for name, f in (("New", written(s)), ("Earlier", earlier_layout(s))):
        url = put(f, tmp_path / f"{name}.gelscribe")
        one = GelPackage.read(url)
        assert one.project == s.figures[0] and one.image_data == image(1)
        with pytest.raises(ProjectError):
            one.write(url)
        with pytest.raises(ProjectError):
            GelPackage.create(image(5), "x.png").write(url)
        assert files(url) == f
    for name in ("figure-1.json", "FIGURE-1.JSON", "figure-2.json", "figures.json", "project.json"):
        assert is_reserved_name(name)
    assert not is_reserved_name("figure-0.json") and not is_reserved_name("figure-1.png")
    # whether someone else changed the project is seen in every figure's file
    from gelscribe.core.figures import json_on_disk
    url = tmp_path / "New.gelscribe"
    for n in ("figure-1.json", "figure-2.json"):
        was = json_on_disk(url)
        (url / n).write_text("{}")
        assert was is not None and json_on_disk(url) != was


def test_images_are_shared_by_bytes_and_numbered_by_name(tmp_path):
    s = FigureSet.of(figure("gel.png", 1, gels=2))   # gel.png and gel-2.png
    assert s.add_figure(figure("gel.png", 1)) == 2   # the same scan again: one file
    assert s.figures[1].image == "gel.png" and len(s.images) == 2
    s.add_figure(figure("GEL.png", 5))   # the same name, other bytes: numbered
    assert s.figures[2].image == "GEL_1.png" and s.images["GEL_1.png"] == image(5)
    # a gel added to figure 2 with the bytes of figure 1's second gel shares that file; a taken name with other bytes is numbered
    two = s.package(2)
    two.add_strip(image(201), "anything.png")
    assert two.project.strips[0].image == "gel-2.png"
    two.add_strip(image(9), "gel-2.png")
    assert two.project.strips[1].image == "gel-2_1.png"
    s.replace(2, two)
    assert len(s.images) == 4
    # a renamed image takes its overlay's scan names along
    zipped = GelPackage.create_from_licor_scan(LicorScan("S", "S.zip", ("gel.png", raw_scan(900)), ("S_800.TIF", raw_scan(300))))
    n = s.add_figure(zipped)
    o = s.figures[n - 1].strips[-1].overlay
    assert s.figures[n - 1].image == "gel_2.png" and (o.red, o.green) == ("gel_2.png", "S_800.TIF")   # (GEL_1.png is taken)
    s.write(tmp_path / "P.gelscribe")
    assert FigureSet.read(tmp_path / "P.gelscribe") == s


def test_an_image_stays_while_another_figure_uses_it():
    s = FigureSet.of(figure("gel.png", 1, gels=2))
    s.add_figure(figure("b.png", 2))
    two = s.package(2)
    two.add_strip(image(201), "x.png")   # figure 1's gel-2.png
    s.replace(2, two)
    one = s.package(1)
    assert one.remove_strip(1) is None   # nothing to delete: figure 2 has it
    s.replace(1, one)
    assert "gel-2.png" in s.images
    assert s.remove_figure(2) == ["b.png", "gel-2.png"]   # what only it used is said, to delete from the folder
    assert sorted(s.images) == ["gel.png"]
    assert why(lambda: s.remove_figure(1)) == "a project needs at least one figure"
    assert why(lambda: s.remove_figure(4)) == "there is no figure 4 (the project has 1)"


# ---------------------------------------------------------------------------------------------------- names


def test_a_figure_with_a_title_is_named_by_it():
    s = FigureSet.of(figure("a.png", 1))   # a new figure's title is its file's name
    two, three = figure("b.png", 2), figure("c.png", 3)
    two.project.title, three.project.title = "  Sample X\nat 2 h ", None   # the first line, trimmed
    s.add_figure(two)
    s.add_figure(three)
    assert s.names == ["a", "Sample X", "Figure 3"]
    s.rename(1, "Blot A")   # a name of its own comes first
    assert s.names == ["Blot A", "Sample X", "Figure 3"]
    s.rename(1, "")
    assert s.name(1) == "a"
    # a figure named by its title keeps it wherever it goes; one named for its number keeps that number
    s.move_figure(3, 1)
    assert s.names == ["Figure 3", "a", "Sample X"] and s.figures[1].figure_name is None and s.figures[2].figure_name is None
    s.figures[1].title = "Changed"
    assert s.name(2) == "Changed"
    assert s.duplicate_figure(2) == 3 and s.name(3) == "Changed copy"


def test_a_figure_keeps_its_name():
    def untitled(name, seed):   # no title, so named for its number
        pkg = figure(name, seed)
        pkg.project.title = None
        return pkg
    s = FigureSet.of(untitled("a.png", 1))
    s.add_figure(untitled("b.png", 2))
    s.add_figure(untitled("c.png", 3))
    assert s.names == ["Figure 1", "Figure 2", "Figure 3"] and all(p.figure_name is None for p in s.figures)
    s.move_figure(3, 1)
    assert s.names == ["Figure 3", "Figure 1", "Figure 2"] and [p.image for p in s.figures] == ["c.png", "a.png", "b.png"]
    assert s.duplicate_figure(2) == 3
    assert s.names == ["Figure 3", "Figure 1", "Figure 1 copy", "Figure 2"] and s.figures[2].image == "a.png"
    s.remove_figure(1)
    assert s.names == ["Figure 1", "Figure 1 copy", "Figure 2"]
    s.rename(2, "  Blot\nB  ")
    assert s.name(2) == "Blot B"
    s.rename(2, "   ")
    assert s.figures[1].figure_name is None
    s.reorder([3, 1, 2])   # the second, now unnamed, keeps the name it had at its place
    assert s.names == ["Figure 2", "Figure 1", "Figure 2"] and s.figures[2].figure_name == "Figure 2"
    s.reorder([1, 1, 2])   # not every figure once: nothing happens
    assert s.names == ["Figure 2", "Figure 1", "Figure 2"]


def test_export_file_names():
    s = FigureSet.of(figure("a.png", 1))
    for n in range(3):
        s.duplicate_figure(1)
    for n, name in enumerate(["Figure 1", "A/B: c", "figure 1", "Figure 1"]):
        s.rename(n + 1, name)
    assert s.export_stems("P") == ["P - Figure 1", "P - A-B- c", "P - figure 1 (2)", "P - Figure 1 (3)"]
    assert safe_file_name("..x") == "x" and safe_file_name(" / ") == "-" and safe_file_name("") == "Figure"


# ---------------------------------------------------------------------------------------------------- damaged projects


def test_a_damaged_list_is_said(tmp_path):
    s = FigureSet.of(figure("gel.png", 1))
    s.add_figure(figure("b.png", 2))
    whole = written(s)
    tried = iter(range(100))

    def said(**change) -> str:
        f = {k: v for k, v in {**whole, **change.pop("f", {})}.items() if v is not None}
        url = put(f, tmp_path / f"{next(tried)}.gelscribe")
        return why(lambda: FigureSet.read(url), ProjectError)
    assert said(f={"figure-2.json": None}) == "Not a GelScribe project: the figure file figure-2.json is missing from it"
    assert "b.png" in said(f={"b.png": None}) and "missing" in said(f={"b.png": None})
    for bad in ('{"figures": ["figure-2.json"]}', '{"figures": ["project.json", "../x.json"]}', '{"figures": ["figure-1.json", "project.json"]}',
                '{"figures": ["figure-1.json", "Figure-1.json"]}', '{"figures": []}', '{"figures": 3}', "[]", "nonsense", ""):
        assert said(f={"figures.json": bad.encode()}) == "Not a GelScribe project: figures.json can't be read", bad
    # several figures with no list: not taken for a project of one
    assert said(f={"figures.json": None}).startswith("Not a GelScribe project: no project.json")


def small_project() -> FigureSet:
    def small(seed):
        return image(seed, 40, 30)
    pkg = GelPackage.create(small(1), "a.png")
    pkg.add_strip(small(2), "b.png")
    ops.set_dividers(pkg.project, [12, 25], 40, 30)
    s = FigureSet.of(pkg)
    s.add_figure(GelPackage.create(small(3), "c.png"))
    return s


@pytest.mark.parametrize("earlier,file", [(False, "figure-1.json"), (False, "figures.json"), (False, "figure-2.json"), (True, "project.json")])
def test_a_stray_byte_anywhere_is_said(tmp_path, earlier, file):
    s = small_project()
    url = put(earlier_layout(s) if earlier else written(s), tmp_path / "P.gelscribe")
    good = (url / file).read_bytes()
    for byte, step in ((0xFF, 23), (0x80, 61), (0xC3, 61), (0x00, 61)):
        for at in range(0, len(good), step):
            bad = bytearray(good)
            bad[at] = byte
            (url / file).write_bytes(bad)
            said = why(lambda: FigureSet.read(url), ProjectError)
            assert said.startswith(f"Not a GelScribe project: {file} "), (byte, at, said)


def test_another_encoding_is_said(tmp_path):
    f = earlier_layout(small_project())
    url = put(f, tmp_path / "P.gelscribe")
    text = f["project.json"].decode()
    for bad in (text.encode("utf-16"), text.encode("utf-16-le"), text.encode("utf-32"), b""):
        (url / "project.json").write_bytes(bad)
        assert why(lambda: FigureSet.read(url), ProjectError).startswith("Not a GelScribe project: project.json isn't ")
    (url / "project.json").write_bytes(b"\xef\xbb\xbf" + text.encode())   # a byte order mark was always taken, and still is
    assert FigureSet.read(url).count == 2


def test_a_folder_or_a_dead_link_in_place_of_a_file_is_said(tmp_path):
    s, n = small_project(), iter(range(100))
    for earlier, file in [(True, "project.json"), (True, "figures.json"), (True, "a.png"), (False, "figures.json"), (False, "figure-1.json"),
                          (False, "figure-2.json"), (False, "a.png"), (False, "b.png"), (False, "c.png")]:
        for odd in ("folder", "link"):
            if odd == "link" and sys.platform == "win32":
                continue
            url = put(earlier_layout(s) if earlier else written(s), tmp_path / f"{next(n)}.gelscribe")
            (url / file).unlink()
            if odd == "folder":
                (url / file).mkdir()
            else:
                os.symlink("/nowhere/at/all", url / file)
            said = why(lambda: FigureSet.read(url), ProjectError)
            assert said.startswith("Not a GelScribe project: ") and file in said, (earlier, file, odd, said)


def test_damaged_labels_are_refused():
    good = LabelScheme.of(GelProject(image="gel.png", title="Sample X"), False).dumps()
    assert LabelScheme.loads(good).title == "Sample X"
    for bad in ("", "{", good[:-3], "[]", "7", good.replace('"', "\x00", 1)):
        with pytest.raises(Exception):
            LabelScheme.loads(bad)


# ---------------------------------------------------------------------------------------------------- two gels with the same bytes


def test_gels_of_one_figure_keep_their_own_files(tmp_path):
    twice = GelPackage.create(image(1), "g1.png")   # the same scan twice in one figure: two files, the second gel mirrored
    twice.add_strip(image(2), "g2.png")
    twice.add_strip(image(2), "g2.png")
    twice.project.strips[1].flip = "horizontal"
    own_names = ["g1.png", "g2.png", "g2_1.png"]
    assert image_names(twice.project) == own_names
    # into a project with none of them, added or pasted
    for i, pkg in enumerate((twice, read_clip(clip_data(twice, "x"))[0])):
        s = FigureSet.of(figure("other.png", 9))
        s.add_figure(pkg)
        assert image_names(s.figures[1]) == own_names and s.images["g2.png"] == s.images["g2_1.png"] == image(2)
        s.write(tmp_path / f"{i}.gelscribe")
        assert FigureSet.read(tmp_path / f"{i}.gelscribe") == s
    # into a project that has the scan once: one gel shares it, the other gets a file of its own
    once = FigureSet.of(figure("scan.png", 2))
    once.add_figure(twice)
    names = image_names(once.figures[1])
    assert names[1] == "scan.png" and len({name_key(n) for n in names}) == 3
    assert [once.images[n] for n in names] == [image(1), image(2), image(2)]
    # into its own project, or duplicated: every gel shares the file it came from
    own = FigureSet.of(twice)
    own.add_figure(twice)
    own.duplicate_figure(1)
    assert all(image_names(f) == own_names for f in own.figures) and len(own.images) == 3
    # a zip whose two channels are the same picture
    z = FigureSet.of(figure("other.png", 9))
    z.add_figure(GelPackage.create_from_licor_scan(LicorScan("S", "S.zip", ("S_700.TIF", raw_scan(500)), ("S_800.TIF", raw_scan(500)))))
    assert image_names(z.figures[1])[:2] == ["S_700.TIF", "S_800.TIF"]
    assert z.figures[1].strips[-1].overlay.green == "S_800.TIF"


# ---------------------------------------------------------------------------------------------------- writes that don't finish


def changes() -> list:
    """The changes a write can be asked for, and the files each starts from: today's layout, and the earlier one."""
    s = FigureSet.of(figure("a.png", 1))
    s.add_figure(figure("b.png", 2, gels=2))
    s.add_figure(figure("c.png", 3))
    out = []

    def add(name, before, change):
        after = before.copy()
        change(after)
        out.append((name, before, after, written(before)))
        if before.count > 1:
            out.append((name + ", from the earlier layout", before, after, earlier_layout(before)))

    def new_gel(x):
        two = x.package(2)
        two.add_strip(image(50), "new.png")
        x.replace(2, two)
    add("reorder with figure 1", s, lambda x: x.reorder([2, 1, 3]))
    add("reorder without figure 1", s, lambda x: x.reorder([1, 3, 2]))
    add("remove figure 1", s, lambda x: x.remove_figure(1))
    add("remove the last figure", s, lambda x: x.remove_figure(3))
    add("add a figure", s, lambda x: x.add_figure(figure("d.png", 4)))
    add("add a gel to figure 2", s, new_gel)
    add("edit figure 1", s, lambda x: setattr(x.figures[0], "title", "edited"))
    two = s.copy()
    two.remove_figure(3)
    add("back to one figure", two, lambda x: x.remove_figure(2))
    add("back to one figure, the second", two, lambda x: x.remove_figure(1))
    one = two.copy()
    one.remove_figure(2)
    add("a second figure", one, lambda x: x.add_figure(figure("d.png", 4)))
    return out


class Stopped(OSError):
    pass


CHANGES = changes()


@pytest.mark.parametrize("name,before,after,start", CHANGES, ids=[c[0] for c in CHANGES])
def test_a_write_that_stops_leaves_the_project(tmp_path, monkeypatch, name, before, after, start):
    """Every step of every change: stopped there with an error, the folder is as it was, byte for byte; and what is on disk at that
    step, as a kill would leave it, opens."""
    from gelscribe.core import figures
    url = tmp_path / "P.gelscribe"

    def fresh():
        shutil.rmtree(url, ignore_errors=True)
        put(start, url)
        (url / "notes.txt").write_text("mine")   # a file of the user's own stays
    steps, stop_at = [], [None]

    def counted(real):
        def call(*a, **k):
            if stop_at[0] is not None and len(steps) == stop_at[0]:
                steps.append(None)
                raise Stopped("stopped here")
            if stop_at[0] is None:   # what a kill leaves
                left = tmp_path / f"kill-{len(steps)}.gelscribe"
                copytree(url, left)
            steps.append(real)
            return real(*a, **k)
        return call
    copytree = shutil.copytree
    real_replace, real_unlink, real_write = os.replace, Path.unlink, Path.write_bytes

    def armed():
        m = pytest.MonkeyPatch()
        m.setattr(figures.os, "replace", counted(real_replace))
        m.setattr(Path, "unlink", unlink)
        m.setattr(Path, "write_bytes", counted(real_write))
        return m
    counted_unlink = counted(real_unlink)

    def unlink(self, *a, **k):   # clearing away what isn't there is no step
        return counted_unlink(self, *a, **k) if self.exists() else real_unlink(self, *a, **k)
    monkeypatch.setattr(shutil, "copytree", copytree)
    fresh()
    old = files(url)
    real_copy = shutil.copyfile
    with monkeypatch.context() as _:
        m = armed()
        try:
            after.write(url)
        finally:
            m.undo()
    assert FigureSet.read(url) == after and files(url)["notes.txt"] == b"mine"
    assert not any(n.startswith(".") for n in files(url))   # nothing left behind
    assert {n for n in files(url) if n.endswith(".json")} == set(after.json_files())   # the new layout, and only it
    count = len(steps)
    assert count > 0 and real_copy is shutil.copyfile
    for i in range(count):
        left = tmp_path / f"kill-{i}.gelscribe"
        FigureSet.read(left)   # it opens
        shutil.rmtree(left)
    for i in range(count):
        fresh()
        steps.clear()
        stop_at[0] = i
        m = armed()
        try:
            with pytest.raises(Stopped):
                after.write(url)
        except pytest.fail.Exception:   # the step only cleared a leftover away: the write is whole
            assert FigureSet.read(url) == after
            continue
        finally:
            m.undo()
        assert files(url) == old, f"an error at step {i}"


@pytest.mark.skipif(sys.platform == "win32" or not hasattr(os, "geteuid") or os.geteuid() == 0, reason="needs a folder that can't be written")
def test_a_folder_that_cannot_be_written_stays_as_it_is(tmp_path):
    _name, before, after, _ = CHANGES[0]
    url = tmp_path / "P.gelscribe"
    before.write(url)
    old = files(url)
    url.chmod(0o555)
    try:
        with pytest.raises(OSError):
            after.write(url)
        assert files(url) == old
    finally:
        url.chmod(0o755)


@pytest.mark.skipif(sys.platform == "win32", reason="links and modes")
def test_a_rewritten_folder_keeps_what_is_in_it(tmp_path):
    _name, before, after, _ = CHANGES[0]
    real, link = tmp_path / "P.gelscribe", tmp_path / "L.gelscribe"
    before.write(real)
    (real / "more").mkdir()
    (real / "more" / "n.txt").write_text("n")
    real.chmod(0o750)
    link.symlink_to(real)
    after.write(link)   # through a link: the link stays one
    assert link.is_symlink() and FigureSet.read(real) == after
    assert (real / "more" / "n.txt").read_text() == "n" and real.stat().st_mode & 0o777 == 0o750


# ---------------------------------------------------------------------------------------------------- one figure on the clipboard


def labeled_figure() -> GelPackage:
    """A figure with three gels, labels and a title."""
    pkg = GelPackage.create(image(1), "gel.png")
    pkg.add_strip(image(2), "gel-2.png")
    pkg.add_strip(image(3, 280), "gel-3.tif")
    ops.set_dividers(pkg.project, [95, 165], 300, 120)
    ops.apply_quick_labels(pkg.project, "L|P1|P2")
    pkg.project.title = "Sample X\nsecond line"
    return pkg


def clip(pkg, change=lambda d: None) -> bytes:
    """A clipboard made by hand: the dictionary clip_data writes, with `change` applied."""
    d = {"format": 1, "name": "N", "project": pkg.project.dumps().encode(), "images": {pkg.project.image: pkg.image_data, **pkg.strip_images}}
    change(d)
    return plistlib.dumps(d, fmt=plistlib.FMT_BINARY)


def test_a_figure_comes_back_from_the_clipboard_exactly():
    pkg = labeled_figure()
    data = clip_data(pkg, "Sample X")
    assert data[:8] == b"bplist00"
    d = plistlib.loads(data)
    assert set(d) == {"format", "name", "project", "images"} and d["format"] == 1 and d["name"] == "Sample X"
    assert d["project"] == pkg.project.dumps().encode() and set(d["images"]) == {"gel.png", "gel-2.png", "gel-3.tif"}
    back, name = read_clip(data)
    assert name == "Sample X"
    # the images byte for byte, so the fingerprints taken on import still match
    assert back.image_data == pkg.image_data and back.strip_images == pkg.strip_images
    assert back.image_intact and back.strip_intact(1) and back.strip_intact(2)
    assert hashlib.sha256(back.image_data).hexdigest() == pkg.project.image_sha256
    expected = GelPackage(GelProject.loads(pkg.project.dumps()), pkg.image_data, dict(pkg.strip_images))   # as read from disk
    expected.normalize()
    assert back.project == expected.project and back.project.rows == pkg.project.rows and back.project.title == pkg.project.title


def test_a_figure_of_a_project_goes_with_its_shown_name_and_only_its_own_images():
    s = FigureSet.of(labeled_figure())
    blot = GelPackage.create(image(7), "blot.png")
    blot.project.title = None
    s.add_figure(blot)
    s.add_figure(GelPackage.create(image(8), "other.png"), "P1 time course")

    def pasted(n):
        return read_clip(clip_data(s.package(n), s.name(n)))
    two, name = pasted(2)   # no name and no title of its own: it goes as the project showed it
    assert name == "Figure 2" and two.project.figure_name is None
    assert two.project.image == "blot.png" and not two.strip_images and not two.other_images
    three, name = pasted(3)
    assert name == three.project.figure_name == "P1 time course"
    one, name = pasted(1)
    assert name == "Sample X" and len(one.project.strips) == 2


def test_everything_else_on_the_clipboard_is_refused():
    pkg = labeled_figure()

    def refused(data, what):
        assert why(lambda: read_clip(data), FigureError) == "The clipboard doesn't hold a GelScribe figure.", what

    def without(key):
        def change(d):
            d["images"] = {k: v for k, v in d["images"].items() if k != key}
        return change
    refused(b"", "nothing")
    refused(b"not a property list", "text")
    refused(plistlib.dumps(["format", 1], fmt=plistlib.FMT_BINARY), "an array")
    for bad in (2, "1", True, 1.5):
        refused(clip(pkg, lambda d: d.update(format=bad)), f"format {bad!r}")
    for key in ("format", "project", "images"):
        refused(clip(pkg, lambda d: d.pop(key)), f"no {key}")
    refused(clip(pkg, lambda d: d.update(project=b"{not json")), "JSON that doesn't decode")
    refused(clip(pkg, lambda d: d.update(project="{}")), "the project as text")
    refused(clip(pkg, lambda d: d.update(images={"gel.png": "bytes"})), "an image that isn't bytes")
    refused(clip(pkg, without("gel-3.tif")), "a gel's image missing")
    refused(clip(pkg, without("gel.png")), "the main image missing")
    good = pkg.project.dumps().encode()
    for at in range(0, 600, 7):
        refused(clip(pkg, lambda d: d.update(project=good[:at] + b"\xff" + good[at + 1:])), f"a stray byte at {at}")
    for bad in ("project.json", "figures.json", "figure-2.json", "../gel.png", "a/gel.png"):   # a name a project can't hold
        p = pkg.project.copy()
        p.image = bad
        refused(clip(GelPackage(p, pkg.image_data, pkg.strip_images)), bad)


def test_a_missing_name_falls_back_to_the_figures_own():
    pkg = labeled_figure()
    assert read_clip(clip(pkg, lambda d: d.pop("name")))[1] == "Sample X"   # its title's first line
    pkg.project.figure_name = "P1"
    assert read_clip(clip(pkg, lambda d: d.pop("name")))[1] == "P1"


# ---------------------------------------------------------------------------------------------------- a project of the Mac app


#: what the Mac app wrote for two linked channels (the lists shortened), with keys a later version may add
MAC_PROJECT = {
    "annotations": [{"marker": "arrow", "side": "right", "text": "band", "y": 60}],
    "display": {"bands_dark": True, "black": 0.16777294575417714, "gamma": 1, "invert": False, "white": 0.8605935759517815},
    "figure_name": "Blot A", "fill_mode": "background", "fill_padding": True, "image": "S_700.png",
    "ladder": {"bands": [{"auto": True, "size": 180, "y": 40}, {"auto": True, "size": 130, "y": 70},
                         {"auto": True, "size": 180, "strip": 1, "y": 40}, {"auto": True, "size": 130, "strip": 1, "y": 70}],
               "lane": 1, "side": "left", "sizes": [180, 130, 100], "unit": "kDa"},
    "lanes": {"centers": [50, 150, 250], "dividers": [{"dot_y": 42, "x_bottom": 100, "x_top": 100}, {"dot_y": 42, "x_bottom": 200, "x_top": 200}],
              "outer_lanes": True, "width": 85},
    "later_feature": {"a": [1, 2.5, None], "b": "é"},
    "measurements": {"background": "border", "border": 3, "boxes": [{"box": [120, 30, 180, 50], "loading_control": True, "name": "C"}]},
    "rotate_deg": 0, "rows": [{"labels": ["L", "1", "2"], "type": "lanes"}], "strict": True,
    "strips": [{"display": {"bands_dark": True, "black": 0.17, "gamma": 1, "invert": False, "white": 0.86}, "image": "S_800.png",
                "later_setting": 4, "own_ladder": True, "rotate_deg": 0, "same_scan_as": "S_700.png", "scale": 1, "shift": 0, "strict": False}],
    "style": {"border": True, "font": "Arial", "gel_width_in": 3.2, "group_line_inset": 0.12, "label_sep": 1.1, "leader_pt": 3,
              "line_width_pt": 0.6, "row_gap_pt": 3, "size": 7, "text_sizes": {}, "tick_len_pt": 3, "title_size": 8},
    "title": "S_700",
}


def test_a_mac_projects_keys_and_the_ones_not_known_yet_survive(tmp_path):
    second = {"image": "b.png", "later_feature": 1, "title": "Two"}
    url = put({"S_700.png": image(1), "S_800.png": image(2), "b.png": image(3), "figure-1.json": json.dumps(MAC_PROJECT).encode(),
               "figure-2.json": json.dumps(second).encode(), "figures.json": b'{"figures": ["figure-1.json", "figure-2.json"]}'},
              tmp_path / "M.gelscribe")
    s = FigureSet.read(url)
    p = s.figures[0]
    assert s.names == ["Blot A", "Two"] and p.strips[0].same_scan_as == "S_700.png" and p.measure.boxes[0].is_loading
    p.title = "changed"
    s.write(url)
    d = json.loads((url / "figure-1.json").read_text(encoding="utf-8"))
    assert d == {**MAC_PROJECT, "title": "changed"}   # nothing else is changed, added or lost
    assert json.loads((url / "figure-2.json").read_text())["later_feature"] == 1
    assert FigureSet.read(url) == s


# ---------------------------------------------------------------------------------------------------- the command line


@pytest.fixture
def b(tmp_path):
    return Bench(tmp_path / "bench")


def test_adding_naming_listing_and_choosing_figures(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    assert b.ok("figures", "P.gelscribe").out == "1\tgel\t1 gel\tgel.png\n"
    assert b.ok("edit", "P.gelscribe", "--add-figure", "other.png").out == "figure 2: other\n"
    assert b.ok("edit", "P.gelscribe", "--add-figure", "gel.png", "--figure-name", "Blot B").out == "figure 3: Blot B\n"
    assert not b.file("P.gelscribe/gel_1.png").exists()   # the same scan: one file
    b.ok("edit", "P.gelscribe", "--figure", 2, "--add-gel", "gel.png")
    assert b.ok("figures", "P.gelscribe").out == "1\tgel\t1 gel\tgel.png\n2\tother\t2 gels\tother.png\n3\tBlot B\t1 gel\tgel.png\n"
    one = b.file("P.gelscribe/figure-1.json").read_bytes()   # an edit of figure 2 leaves figure 1 as it was, byte for byte
    b.ok("edit", "P.gelscribe", "--figure", 2, "--title", "Sample X", "--figure-name", "Second")
    assert b.file("P.gelscribe/figure-1.json").read_bytes() == one
    assert b.figures().figures[1].title == "Sample X" and b.figures().names == ["gel", "Second", "Blot B"]
    b.ok("edit", "P.gelscribe", "--figure-name", "First")   # figure 1 by default
    assert b.figures().names == ["First", "Second", "Blot B"]
    r = b.run("edit", "P.gelscribe", "--figure", 5, "--title", "x")
    assert r.status == 1 and r.err == "gelscribe: there is no figure 5 (the project has 3)\n"
    r = b.run("edit", "P.gelscribe", "--figure", "x", "--title", "x")
    assert r.status == 1 and r.err == "gelscribe: --figure wants a figure number (1 is the first)\n"


def test_ordering_and_removing_figures(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--add-figure", "other.png")
    b.ok("edit", "P.gelscribe", "--add-figure", "gel.png", "--figure-name", "Three")
    assert b.ok("edit", "P.gelscribe", "--figure-order", "3,1,2").out == "1\tThree\n2\tgel\n3\tother\n"
    assert b.figures().figures[0].figure_name == "Three"
    r = b.run("edit", "P.gelscribe", "--figure-order", "1,2")
    assert r.status == 1 and r.err == "gelscribe: --figure-order wants each figure number from 1 to 3 once, first first\n"
    assert b.ok("edit", "P.gelscribe", "--remove-figure", 3).out == "removed figure 3: other\n"
    assert not b.file("P.gelscribe/other.png").exists()   # nothing else used it
    assert not b.file("P.gelscribe/figure-3.json").exists()
    assert b.ok("edit", "P.gelscribe", "--remove-figure", 1).out == "removed figure 1: Three\n"
    assert b.file("P.gelscribe/gel.png").exists() and not b.file("P.gelscribe/figures.json").exists()   # figure 1 uses it
    r = b.run("edit", "P.gelscribe", "--remove-figure", 1)
    assert r.status == 1 and r.err == "gelscribe: a project needs at least one figure\n"
    r = b.run("edit", "P.gelscribe", "--remove-figure", 4)
    assert r.status == 1 and r.err == "gelscribe: there is no figure 4 (the project has 1)\n"
    b.ok("verify", "P.gelscribe")


def test_every_command_works_in_both_layouts(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--dividers", "95,165", "--labels", "a|b|c")
    b.ok("edit", "P.gelscribe", "--add-figure", "other.png")
    b.ok("new", "other.png", "-o", "T.gelscribe")
    s = b.figures()
    put(earlier_layout(s), b.file("E.gelscribe"))
    for p in ("P.gelscribe", "E.gelscribe"):
        before = files(b.file(p))
        for args in (["figures", p], ["verify", p], ["render", p, "-o", "one", "--formats", "png"],
                     ["render", p, "--figure", 2, "-o", "two", "--formats", "png"], ["render", p, "--all-figures", "-o", "all", "--formats", "svg"],
                     ["edit", "T.gelscribe", "--dividers", "95,165", "--scheme-from", p]):
            b.ok(*args)
        assert b.project("T.gelscribe").rows == s.figures[0].rows   # figure 1's labels
        assert b.run("new", "other.png", "-o", p).status == 1   # never a new project over it
        assert files(b.file(p)) == before
        b.ok("edit", p, "--figure", 2, "--title", "Sample X")   # keeps figure 1 and leaves today's layout
        after = b.figures(p)
        assert after.figures[0] == s.figures[0] and after.figures[1].title == "Sample X" and files(b.file(p)) == written(after)


def test_figure_commands_go_on_their_own(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    before = b.bytes()
    message = "gelscribe: --add-figure, --remove-figure and --figure-order each go on their own (--add-figure with --figure-name and --channels)"
    for bad in (["--add-figure", "other.png", "--title", "x"], ["--add-figure", "other.png", "--figure", "1"],
                ["--remove-figure", "1", "--figure-order", "1"], ["--figure-order", "1", "--figure-name", "x"]):
        r = b.run("edit", "P.gelscribe", *bad)
        assert r.status == 2 and r.err.startswith(message), bad
    r = b.run("edit", "P.gelscribe", "--channels", "700", "--title", "x")
    assert r.status == 2 and r.err.startswith("gelscribe: --channels goes with --add-figure (or with new)")
    r = b.run("edit", "P.gelscribe", "--add-figure", "other.png", "--channels", "700")
    assert r.status == 1 and r.err == "gelscribe: --channels is only for a LI-COR zip.\n"
    r = b.run("edit", "P.gelscribe", "--add-figure", "missing.png")
    assert r.status == 1 and r.err == "gelscribe: missing.png: no such image\n"
    assert b.bytes() == before and not b.file("P.gelscribe/figures.json").exists()
    shutil.copy(b.file("P.gelscribe/project.json"), b.file("bare.json"))   # a bare config next to its image has room for one figure
    r = b.run("edit", "bare.json", "--add-figure", "other.png")
    assert r.status == 1 and r.err == "gelscribe: Figures can only be added to a .gelscribe project.\n"


def test_a_zip_becomes_a_figure(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    b.file("S.zip").write_bytes(make_zip([("S/S_700.TIF", raw_scan(900)), ("S/S_800.TIF", raw_scan(300))]))
    assert b.ok("edit", "P.gelscribe", "--add-figure", "S.zip").out == "figure 2: S_700\n"
    assert b.ok("edit", "P.gelscribe", "--add-figure", "S.zip", "--channels", "800", "--figure-name", "800 only").out == "figure 3: 800 only\n"
    assert b.ok("figures", "P.gelscribe").out == "1\tgel\t1 gel\tgel.png\n2\tS_700\t3 gels\tS_700.TIF\n3\t800 only\t1 gel\tS_800.TIF\n"
    r = b.ok("verify", "P.gelscribe")
    assert "figure 2: intact: S_800.TIF matches its recorded SHA-256" in r.out
    assert "figure 1: intact: gel.png matches its recorded SHA-256" in r.out


def test_rendering_one_or_every_figure(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    b.ok("edit", "P.gelscribe", "--add-figure", "other.png", "--figure-name", "A/B")
    b.ok("edit", "P.gelscribe", "--add-figure", "other.png", "--figure-name", "a/b")
    assert b.ok("render", "P.gelscribe", "--figure", 2, "-o", "two", "--formats", "png").out.endswith("two.png\n")
    assert SourceImage(b.file("two.png").read_bytes()).width > 650   # other.png is 700 wide, gel.png 620
    b.ok("render", "P.gelscribe", "--all-figures", "-o", "out", "--formats", "pdf,svg")
    assert sorted(p.name for p in b.file("out").iterdir()) == ["P - A-B.pdf", "P - A-B.svg", "P - a-b (2).pdf", "P - a-b (2).svg", "P - gel.pdf",
                                                               "P - gel.svg"]
    b.ok("render", "P.gelscribe", "--all-figures", "--formats", "png")   # next to the project
    assert b.file("P - gel.png").exists()
    r = b.run("render", "P.gelscribe", "--figure", 4)
    assert r.status == 1 and r.err == "gelscribe: there is no figure 4 (the project has 3)\n"
    r = b.run("render", "P.gelscribe", "--figure", 1, "--all-figures")
    assert r.status == 2 and r.err.startswith("gelscribe: --figure and --all-figures don't go together")


def test_a_gel_shared_by_two_figures_stays_when_one_lets_it_go(b):
    b.two_gels()
    b.ok("edit", "P.gelscribe", "--add-figure", "gel.png")
    b.ok("edit", "P.gelscribe", "--figure", 2, "--add-gel", "other.png")
    assert not b.file("P.gelscribe/other_1.png").exists()   # shared, not copied
    b.ok("edit", "P.gelscribe", "--remove-gel", 2)   # figure 1 lets it go
    assert b.file("P.gelscribe/other.png").exists()
    assert "figure 2: intact: other.png matches its recorded SHA-256" in b.ok("verify", "P.gelscribe").out
    b.ok("edit", "P.gelscribe", "--figure", 2, "--remove-gel", 2)   # now nobody uses it
    assert not b.file("P.gelscribe/other.png").exists()
