"""Updates on Windows, through WinSparkle: its window shows what's new, downloads the new installer and runs it. An installer is only
run if it is signed with GelScribe's own key. When and whether to check is decided in updates.py, as everywhere else; WinSparkle's own
timer is off.

Only a copy that the installer installed updates itself. The unzipped program, and GelScribe run from its source, get the notice with a
link instead."""
from __future__ import annotations

import base64
import ctypes
import sys
import threading
from pathlib import Path
from typing import Callable, Optional

from PySide6.QtCore import QObject, Signal

from .. import __version__
from ..core import updates

KEY_FILE = Path(__file__).with_name("resources") / "update-key.txt"
ANSWER_SECONDS = 10.0   # how long WinSparkle's thread waits for the app to say whether it can close


def public_key(file: Path = KEY_FILE) -> Optional[str]:
    """The public half of the key updates are signed with; None when this copy was built without one."""
    try:
        key = file.read_text(encoding="ascii").strip()
        return key if len(base64.b64decode(key, validate=True)) == 32 else None
    except (OSError, ValueError):
        return None


def library() -> Optional[Path]:
    """WinSparkle.dll, when this is a copy the installer installed (its uninstaller is next to GelScribe.exe)."""
    if sys.platform != "win32" or not getattr(sys, "frozen", False):
        return None
    dll = Path(getattr(sys, "_MEIPASS", "")) / "WinSparkle.dll"
    return dll if dll.is_file() and any(Path(sys.executable).parent.glob("unins*.exe")) else None


class WinUpdates(QObject):
    """dll: WinSparkle, loaded. can_close and close are called on the main thread, whichever thread WinSparkle asks from."""
    _asked = Signal(object)
    _close = Signal()
    #: a check got an answer from the server (there is an update, or there is none)
    answered = Signal()

    def __init__(self, dll, key: str, can_close: Callable[[], bool], close: Callable[[], object]):
        super().__init__()
        self.dll = dll
        self.can_close = can_close
        self._asked.connect(self._answer)
        self._close.connect(close)
        c, w = ctypes.c_char_p, ctypes.c_wchar_p
        dll.win_sparkle_set_appcast_url.argtypes = [c]
        dll.win_sparkle_set_eddsa_public_key.argtypes = [c]
        dll.win_sparkle_set_eddsa_public_key.restype = ctypes.c_int
        dll.win_sparkle_set_app_details.argtypes = [w, w, w]
        dll.win_sparkle_set_registry_path.argtypes = [c]
        dll.win_sparkle_set_lang.argtypes = [c]
        dll.win_sparkle_set_automatic_check_for_updates.argtypes = [ctypes.c_int]
        yes_no, plain = ctypes.CFUNCTYPE(ctypes.c_int), ctypes.CFUNCTYPE(None)
        # kept here for as long as the DLL may call them
        self._callbacks = [yes_no(self._may_close), plain(self._close.emit), plain(self.answered.emit), plain(self.answered.emit)]
        for name, call in zip(("can_shutdown", "shutdown_request", "did_find_update", "did_not_find_update"), self._callbacks):
            f = getattr(dll, f"win_sparkle_set_{name}_callback")
            f.argtypes = [type(call)]
            f(call)
        dll.win_sparkle_set_app_details("GelScribe", "GelScribe", __version__)
        dll.win_sparkle_set_registry_path(b"Software\\GelScribe\\Updates")
        dll.win_sparkle_set_lang(b"en")   # like the rest of GelScribe
        dll.win_sparkle_set_appcast_url(updates.WINDOWS_FEED.encode())
        if not dll.win_sparkle_set_eddsa_public_key(key.encode()):
            raise ValueError("WinSparkle doesn't accept the update key")
        dll.win_sparkle_set_automatic_check_for_updates(0)
        dll.win_sparkle_init()

    def check(self, manual: bool) -> None:
        """manual: says what it found, also when there is nothing. Otherwise only a newer version shows a window."""
        (self.dll.win_sparkle_check_update_with_ui if manual else self.dll.win_sparkle_check_update_without_ui)()

    def stop(self) -> None:
        self.dll.win_sparkle_cleanup()

    # on WinSparkle's own thread
    def _may_close(self) -> int:
        """Before it runs the installer. With unsaved changes the answer is no, and WinSparkle asks the user to save first."""
        answer = {"done": threading.Event(), "yes": False}
        self._asked.emit(answer)
        answer["done"].wait(ANSWER_SECONDS)
        return int(answer["yes"])

    # on the main thread
    def _answer(self, answer: dict) -> None:
        try:
            answer["yes"] = bool(self.can_close())
        finally:
            answer["done"].set()


def start(can_close: Callable[[], bool], close: Callable[[], object]) -> Optional[WinUpdates]:
    """The updater, or None where there is none: then a new version is only announced, with a link."""
    path, key = library(), public_key()
    if path is None or key is None:
        return None
    try:
        return WinUpdates(ctypes.CDLL(str(path)), key, can_close, close)
    except (OSError, AttributeError, ValueError):
        return None
