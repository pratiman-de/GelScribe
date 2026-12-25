"""A LI-COR Image Studio export zip, read in memory: the scan's two channels (X_700.TIF, X_800.TIF) found among the other files
it holds (X_acq.txt, X_scanner.log, X_TH.jpg, a folder named after the scan, __MACOSX/ debris). Nothing is ever written to disk
under an entry's name, and only the channel files are decompressed. The same rules and messages as the Mac app's reader."""
from __future__ import annotations

import io
import re
import struct
import zipfile
import zlib
from dataclasses import dataclass
from typing import Optional

#: an entry bigger than this once unzipped is refused (a zip bomb's header can lie, so reading is capped too)
MAX_ENTRY = 1 << 30
UNREADABLE = "The zip file could not be read."
NO_SCAN = "This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF."
_CHANNEL = re.compile(r"^(.+)_(700|800)\.tiff?$", re.IGNORECASE)


class LicorZipError(Exception):
    """Why a zip can't be opened as a scan; str() is the message the user sees."""


@dataclass(frozen=True)
class LicorScan:
    """What a zip holds: the scan's name, the zip's own file name, and each channel as (base name, bytes) or None."""
    scan: str
    zip_name: str
    c700: Optional[tuple[str, bytes]]
    c800: Optional[tuple[str, bytes]]


def is_zip_data(data: bytes) -> bool:
    """A zip by its first four bytes (a file with entries, or an empty one), whatever its name says."""
    return data[:4] in (b"PK\x03\x04", b"PK\x05\x06")


def is_zip_file(path) -> bool:
    try:
        with open(path, "rb") as f:
            return is_zip_data(f.read(4))
    except OSError:
        return False


def _uses_zip64(data: bytes, z: zipfile.ZipFile) -> bool:
    """Whether the archive or any entry is ZIP64 (the Mac reader doesn't read those): a ZIP64 end-of-directory locator, a count or
    size or offset that is saturated, or a ZIP64 extra field (0x0001) in a central or local header."""
    end = data.rfind(b"PK\x05\x06")
    if end >= 20 and data[end - 20:end - 16] == b"PK\x06\x07":
        return True
    if end >= 0 and len(data) >= end + 22:
        _sig, _disk, _dir_disk, n_here, n_all, size, offset, _c = struct.unpack("<4sHHHHIIH", data[end:end + 22])
        if 0xFFFF in (n_here, n_all) or 0xFFFFFFFF in (size, offset):
            return True
    for info in z.infolist():
        if info.file_size == 0xFFFFFFFF or info.compress_size == 0xFFFFFFFF or info.header_offset == 0xFFFFFFFF:
            return True
        if _has_zip64_extra(info.extra):
            return True
        h = data[info.header_offset:info.header_offset + 30]
        if len(h) == 30 and h[:4] == b"PK\x03\x04":
            n, m = struct.unpack("<HH", h[26:30])
            start = info.header_offset + 30 + n
            if _has_zip64_extra(data[start:start + m]):
                return True
    return False


def _has_zip64_extra(extra: bytes) -> bool:
    i = 0
    while i + 4 <= len(extra):
        tag, size = struct.unpack("<HH", extra[i:i + 4])
        if tag == 0x0001:
            return True
        i += 4 + size
    return False


def _base_name(entry: str) -> Optional[str]:
    """The file name of a zip entry, or None for one to skip (macOS debris, a folder). Either kind of slash separates."""
    parts = entry.replace("\\", "/").split("/")
    if "__MACOSX" in parts[:-1] or parts[-1].startswith("._"):
        return None
    return parts[-1] or None


def read_licor_zip(data: bytes, zip_name: str) -> LicorScan:
    """The scan in a LI-COR export zip. Raises LicorZipError, with a message fit to show, for a zip that can't be read (damaged,
    encrypted, ZIP64, another compression, an entry over 1 GiB), one with no scan in it and one with several."""
    try:
        z = zipfile.ZipFile(io.BytesIO(data))
        if _uses_zip64(data, z):
            raise LicorZipError(UNREADABLE)
        # channels by scan, case-insensitively: key -> {"700": [(scan, base, info)], "800": [...]}
        found: dict[str, dict[str, list]] = {}
        for info in z.infolist():
            base = _base_name(info.filename)
            m = _CHANNEL.match(base) if base else None
            if m:
                found.setdefault(m.group(1).casefold(), {"700": [], "800": []})[m.group(2)].append((m.group(1), base, info))
        if not found:
            raise LicorZipError(NO_SCAN)

        def name_of(c: dict) -> str:   # as spelled in the 700 file, else in the 800 file
            return (c["700"] or c["800"])[0][0]
        if len(found) > 1 or any(len(v) > 1 for c in found.values() for v in c.values()):
            names = sorted((name_of(c) for c in found.values()), key=lambda n: (n.casefold(), n))
            raise LicorZipError(f"This zip holds several scans ({', '.join(names)}). Unzip it and open the scan you want.")
        channels = next(iter(found.values()))
        out = {}
        for ch in ("700", "800"):
            if channels[ch]:
                _scan, base, info = channels[ch][0]
                out[ch] = (base, _read_entry(z, info))
        return LicorScan(name_of(channels), zip_name, out.get("700"), out.get("800"))
    except LicorZipError:
        raise
    except (zipfile.BadZipFile, NotImplementedError, RuntimeError, EOFError, OSError, ValueError, struct.error, zlib.error):   # zlib.error: a damaged deflate stream
        raise LicorZipError(UNREADABLE) from None


def _read_entry(z: zipfile.ZipFile, info: zipfile.ZipInfo) -> bytes:
    if info.flag_bits & 0x1:   # encrypted: never asked for a password
        raise LicorZipError(UNREADABLE)
    if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED) or info.file_size > MAX_ENTRY:
        raise LicorZipError(UNREADABLE)
    with z.open(info) as f:   # the CRC is checked as the end is reached (BadZipFile)
        body = f.read(MAX_ENTRY + 1)
    if len(body) > MAX_ENTRY or len(body) != info.file_size:
        raise LicorZipError(UNREADABLE)
    return body

