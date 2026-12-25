"""Tries an update on this PC. try-update.bat runs it, after build-exe.bat.

It builds GelScribe once more as version 0.9.9 and installs that. It looks for updates on GitHub, like every copy, so it finds the
latest release there once that has GelScribe-Setup.exe and appcast-windows.xml attached.

try-update.bat /local tries it before anything is published: that 0.9.9 looks on this PC (http://localhost) instead, takes updates
signed with a key made here for the trial, and is offered dist\\GelScribe-Setup.exe. Either 0.9.9 is only for this PC: don't pass it on."""
from __future__ import annotations

import base64
import functools
import hashlib
import http.server
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from windows_feed import feed, version_of

HERE = Path(__file__).resolve().parent
PYTHON = HERE.parent          # the folder build-exe.bat is in
TRIAL = HERE / "trial"
OLD, PORT = "0.9.9", 8417
NOTES = "## Trial\n\n- This is a **trial** of the update window.\n- Click Install update. GelScribe closes, is replaced and opens again."


# Ed25519 (RFC 8032), enough to sign one file with a key that is thrown away. Not for real keys: it isn't protected against timing.
P, L = 2 ** 255 - 19, 2 ** 252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
BASE_Y = 4 * pow(5, P - 2, P) % P


def _x(y: int) -> int:
    xx = (y * y - 1) * pow(D * y * y + 1, P - 2, P)
    x = pow(xx, (P + 3) // 8, P)
    if (x * x - xx) % P:
        x = x * pow(2, (P - 1) // 4, P) % P
    return P - x if x % 2 else x


def _add(a, b):
    (x1, y1, z1, t1), (x2, y2, z2, t2) = a, b
    e, f = (y1 - x1) * (y2 - x2) % P, (y1 + x1) * (y2 + x2) % P
    g, h = 2 * t1 * t2 * D % P, 2 * z1 * z2 % P
    q, r, s, t = f - e, h - g, h + g, f + e
    return q * r % P, s * t % P, r * s % P, q * t % P


def _times(n: int) -> bytes:
    """The point n·B, as its 32 bytes."""
    x = _x(BASE_Y)
    out, q = (0, 1, 1, 0), (x, BASE_Y, 1, x * BASE_Y % P)
    while n:
        if n & 1:
            out = _add(out, q)
        q, n = _add(q, q), n >> 1
    z = pow(out[2], P - 2, P)
    return (out[1] * z % P | (out[0] * z % P & 1) << 255).to_bytes(32, "little")


def _number(*parts: bytes) -> int:
    h = hashlib.sha512()
    for p in parts:
        h.update(p)
    return int.from_bytes(h.digest(), "little")


def sign(seed: bytes, data: bytes) -> tuple[bytes, bytes]:
    """(public key, signature)."""
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little") & (2 ** 254 - 8) | 2 ** 254
    public = _times(a)
    r = _number(h[32:], data) % L
    point = _times(r)
    return public, point + ((r + _number(point, public, data) * a) % L).to_bytes(32, "little")


def make_source(public: bytes | None = None) -> None:
    """build\\trial: a copy of what the build needs, as version 0.9.9. public: with this key and this PC's address (/local)."""
    if TRIAL.exists():
        shutil.rmtree(TRIAL)
    (TRIAL / "build").mkdir(parents=True)
    for name in ("GelScribe.spec", "GelScribe.iss", "entry_app.py", "entry_cli.py", "WinSparkle.dll", "WinSparkle-LICENSE.txt"):
        shutil.copy2(HERE / name, TRIAL / "build" / name)
    shutil.copytree(PYTHON / "gelscribe", TRIAL / "gelscribe", ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copy2(next(f for f in (PYTHON / "LICENSE", PYTHON.parent / "LICENSE") if f.is_file()), TRIAL / "LICENSE")
    changes = [("__init__.py", r'^__version__ = ".*"', f'__version__ = "{OLD}"')]
    if public is not None:
        changes.append(("core/updates.py", r'^WINDOWS_FEED = ".*"', f'WINDOWS_FEED = "http://localhost:{PORT}/appcast-windows.xml"'))
    for file, pattern, new in changes:
        path = TRIAL / "gelscribe" / file
        text, n = re.subn(pattern, new, path.read_text(encoding="utf-8"), flags=re.M)
        if n != 1:
            raise SystemExit(f"{file} has changed: the trial can't set its version and address.")
        path.write_text(text, encoding="utf-8")
    if public is not None:
        (TRIAL / "gelscribe" / "app" / "resources" / "update-key.txt").write_text(base64.b64encode(public).decode() + "\n", encoding="ascii")


def inno() -> Path | None:
    for base, rest in (("ProgramFiles(x86)", ""), ("ProgramFiles", ""), ("LOCALAPPDATA", "Programs")):
        if base in os.environ:
            exe = Path(os.environ[base]) / rest / "Inno Setup 6" / "ISCC.exe"
            if exe.is_file():
                return exe
    return None


def build_old(iscc: Path) -> bool:
    print(f"Building GelScribe {OLD}. This takes a few minutes.")
    made = subprocess.run([sys.executable, "-m", "PyInstaller", "--noconfirm", "--log-level", "WARN", "--workpath", str(TRIAL / "work"),
                           "--distpath", str(TRIAL / "dist"), str(TRIAL / "build" / "GelScribe.spec")], cwd=TRIAL).returncode == 0
    if made and subprocess.run([str(iscc), "/Qp", f"/DMyAppVersion={OLD}", str(TRIAL / "build" / "GelScribe.iss")]).returncode == 0:
        return True
    print("The trial version couldn't be built (the reason is above).")
    return False


def install_old() -> None:
    print(f"Installing GelScribe {OLD}. Close GelScribe if it is open, and click through the installer.\n")
    subprocess.Popen([str(TRIAL / "dist" / "GelScribe-Setup.exe")])


def from_github(iscc: Path) -> int:
    if not (PYTHON / "gelscribe" / "app" / "resources" / "update-key.txt").is_file():
        print("The update key (gelscribe\\app\\resources\\update-key.txt) is missing, so GelScribe can't install updates.")
        return 1
    make_source()
    if not build_old(iscc):
        return 1
    install_old()
    print(f"GelScribe {OLD} looks for updates on GitHub. Once the release is published there, open it and choose\n"
          "Help > Check for Updates. Click Install update: it should close and open again as the new version (Help > About).")
    return 0


def from_this_pc(iscc: Path) -> int:
    setup = PYTHON / "dist" / "GelScribe-Setup.exe"
    if not setup.is_file():
        print("dist\\GelScribe-Setup.exe isn't there yet. Run build-exe.bat first.")
        return 1
    version = version_of(PYTHON / "gelscribe")
    installer = setup.read_bytes()
    public, signature = sign(os.urandom(32), installer)
    make_source(public)
    offer = TRIAL / "update"
    offer.mkdir()
    shutil.copy2(setup, offer / setup.name)
    (offer / "appcast-windows.xml").write_text(
        feed(version, NOTES, f"http://localhost:{PORT}/{setup.name}", base64.b64encode(signature).decode(), len(installer)), encoding="utf-8")
    if not build_old(iscc):
        return 1
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(offer))
    with http.server.ThreadingHTTPServer(("127.0.0.1", PORT), handler) as server:
        install_old()
        print(f"When GelScribe {OLD} opens it should offer {version}. Click Install update: it should close and open again as {version}\n"
              "(Help > About). Keep this window open until then, and close it when you are done.\n")
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
    return 0


def main(argv: list[str]) -> int:
    iscc = inno()
    if iscc is None:
        print("Inno Setup 6 isn't installed. Get it from https://jrsoftware.org/isdl.php (free) and run this again.")
        return 1
    return (from_this_pc if "/local" in argv else from_github)(iscc)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
