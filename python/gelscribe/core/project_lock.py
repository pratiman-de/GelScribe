"""Keeps two programs from editing one project at the same time: each reads it, changes it and writes it back while it holds the lock, so
neither loses the other's work. The lock is on a file outside the project, in the user's temporary folder. The system lets go of it
when the program ends, however it ends.

Held by the command line. GelScribe's own window doesn't take it, so whoever holds it still compares the project on disk with what was
read before writing. On a Mac it is the same lock as the Mac app's command line (ProjectLock.swift)."""
from __future__ import annotations

import errno
import hashlib
import os
import sys
import tempfile
import time
import unicodedata
from pathlib import Path
from typing import Optional

#: how long an edit waits for the ones before it, in seconds
PATIENCE = 30.0


class LockError(Exception):
    """Another edit of the project is still running."""


class ProjectLock:
    def __init__(self, fd: int):
        self._fd: Optional[int] = fd

    def release(self) -> None:
        if self._fd is not None:
            fd, self._fd = self._fd, None
            if sys.platform == "win32":
                import msvcrt
                try:
                    os.lseek(fd, 0, os.SEEK_SET)
                    msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
                except OSError:
                    pass
            os.close(fd)

    def __enter__(self) -> "ProjectLock":
        return self

    def __exit__(self, *_) -> None:
        self.release()


def _folders() -> list[Path]:
    """The user's temporary folder as the system names it (the same for every program, whatever TMPDIR says), else this program's."""
    out = []
    if sys.platform == "darwin":
        try:
            named = os.confstr(65537)   # _CS_DARWIN_USER_TEMP_DIR, which Python has no name for
            if named:
                out.append(Path(named))
        except (OSError, ValueError):
            pass
    return out + [Path(tempfile.gettempdir())]


def _try(fd: int) -> bool:
    """Takes the lock on an open file, or says somebody else has it (False). Raises OSError where files can't be locked."""
    try:
        if sys.platform == "win32":
            import msvcrt
            os.lseek(fd, 0, os.SEEK_SET)
            msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError as e:
        if e.errno in (errno.EWOULDBLOCK, errno.EAGAIN, errno.EACCES, errno.EINTR, errno.EDEADLK):
            return False
        raise


def hold(path: Path, wait: float = PATIENCE) -> Optional[ProjectLock]:
    """Waits for the lock of the project at path (which may not exist yet). None when this computer offers no place for the lock file:
    the edit can go on, with the comparison before writing as its only guard. Raises LockError after wait seconds."""
    # one name for one project: links followed, and capitals and accents compared as the disk does
    key = unicodedata.normalize("NFC", os.path.realpath(path)).lower()
    name = "gelscribe-lock-" + hashlib.sha256(key.encode("utf-8", "surrogatepass")).hexdigest()[:32]
    give_up = time.monotonic() + wait
    flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOINHERIT", 0)
    for folder in _folders():
        file = folder / name
        try:
            fd = os.open(file, flags, 0o600)
        except OSError:
            continue
        while True:
            try:
                taken = _try(fd)
            except OSError:
                os.close(fd)
                break
            if taken:
                # the system may have cleared the file away while we waited: then the lock is on a file nobody else will open
                try:
                    if sys.platform == "win32" or os.fstat(fd).st_ino == os.stat(file).st_ino:
                        return ProjectLock(fd)
                except OSError:
                    pass
                os.close(fd)
                try:
                    fd = os.open(file, flags, 0o600)
                except OSError:
                    break
                continue
            if time.monotonic() >= give_up:
                os.close(fd)
                raise LockError(f"Another edit of {Path(path).name} is still running after {int(wait)} seconds, so this one was not made. "
                                "Try again when it has finished.")
            time.sleep(0.02)
    return None
