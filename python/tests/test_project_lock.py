"""Two programs editing one project at the same time: each command waits for the one before it, and none loses another's work. The
commands run as programs of their own, as their users run them."""
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

from gelscribe.core import project_lock
from gelscribe.core.figures import FigureSet
from gelscribe.core.project_lock import LockError, hold
from kit import Bench, why

ROOT = Path(__file__).resolve().parent.parent


@pytest.fixture
def b(tmp_path):
    return Bench(tmp_path)


def begin(b, *args):
    env = {**os.environ, "PYTHONPATH": str(ROOT), "PYTHONDONTWRITEBYTECODE": "1"}
    return subprocess.Popen([sys.executable, "-m", "gelscribe.cli", *map(str, args)], cwd=b.dir, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, encoding="utf-8")


def finish(*programs) -> list:
    """(exit status, messages) of each."""
    return [(p.wait(60), err) for p, (_, err) in [(p, p.communicate(timeout=60)) for p in programs]]


def test_edits_made_at_the_same_time_are_all_kept(b):
    b.ok("new", "gel.png", "-o", "P.gelscribe")
    b.ok("new", "gel.png", "-o", "F.gelscribe")
    names = [begin(b, "edit", "P.gelscribe", "--name", f"N{i}@{10 + 10 * i}") for i in range(5)]
    adds = [begin(b, "edit", "F.gelscribe", "--add-figure", "other.png", "--figure-name", f"F{i}") for i in range(3)]
    news = [begin(b, "new", "gel.png", "-o", "N.gelscribe") for _ in range(3)]
    for status, err in finish(*names, *adds):
        assert status == 0, err
    assert {a.text for a in b.project().annotations} == {f"N{i}" for i in range(5)}
    assert set(b.figures("F.gelscribe").names) == {"gel", "F0", "F1", "F2"}
    # one name for one new project: the first makes it, the others don't replace it
    made = finish(*news)
    assert sorted(status for status, _ in made) == [0, 1, 1] and sum("already exists" in err for _, err in made) == 2


def test_an_edit_waits_for_the_one_before_it(b):
    b.lanes()
    with hold(b.file("P.gelscribe")):
        waiting = begin(b, "edit", "P.gelscribe", "--title", "Waited")
        b.ok("render", "P.gelscribe", "--formats", "svg")   # looking doesn't wait
        time.sleep(1.0)
        assert waiting.poll() is None and b.project().title != "Waited"
    assert finish(waiting)[0][0] == 0 and b.project().title == "Waited"


def test_it_gives_up_and_says_so(b, monkeypatch):
    b.lanes()
    before = b.bytes()
    with hold(b.file("P.gelscribe")):
        said = why(lambda: hold(b.file("P.gelscribe"), 0.1), LockError)
        assert said == ("Another edit of P.gelscribe is still running after 0 seconds, so this one was not made. Try again when it has "
                        "finished.")
        monkeypatch.setattr(project_lock, "hold", lambda path: hold(path, 0.1))
        r = b.run("edit", "P.gelscribe", "--title", "No")
        assert r.status == 1 and "Another edit of P.gelscribe is still running" in r.err and "Traceback" not in r.err
    assert b.bytes() == before
    b.ok("edit", "P.gelscribe", "--title", "Yes")


def test_one_name_for_one_project(b):
    """In any letter case, through a link, and before the project exists; another project isn't held up."""
    b.lanes()
    link = b.file("link.gelscribe")
    try:
        link.symlink_to(b.file("P.gelscribe"), target_is_directory=True)
    except OSError:   # Windows, without the right to make one
        link = b.file("P.gelscribe")
    with hold(b.file("P.gelscribe")), hold(b.file("Q.gelscribe"), 0.1):
        for same in (b.file("p.GELSCRIBE"), link, b.file("q.gelscribe")):
            with pytest.raises(LockError):
                hold(same, 0.1)
    lock = hold(b.file("P.gelscribe"), 0.1)
    lock.release()
    lock.release()   # twice does nothing
    hold(b.file("P.gelscribe"), 0.1).release()


def test_what_the_app_saved_meanwhile_is_not_written_over(b, monkeypatch):
    """The app doesn't take the lock: what it saves while an edit is made stays, and the edit says so."""
    b.lanes()
    read, done = FigureSet.read, []

    def reading(path):
        mine = read(path)
        if not done:   # right after the command read the project, the app saves
            done.append(True)
            theirs = read(path)
            theirs.figures[0].title = "From the app"
            theirs.write(path)
        return mine
    monkeypatch.setattr(FigureSet, "read", staticmethod(reading))
    r = b.run("edit", "P.gelscribe", "--title", "From a command")
    assert done and r.status == 1 and "changed" in r.err, r
    assert b.project().title == "From the app"
    b.ok("edit", "P.gelscribe", "--title", "From a command")   # and the next one goes on from there
    assert b.project().title == "From a command"
