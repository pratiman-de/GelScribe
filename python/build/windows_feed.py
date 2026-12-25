"""Makes appcast-windows.xml, the list of releases an installed GelScribe on Windows reads. Run it on the Mac that has the update key:

    python3 python/build/windows_feed.py NOTES.md GelScribe-Setup.exe

NOTES.md says what's new. The installer is signed with the key in the Mac's keychain (made once by mac/Tools/make-update-key.sh), and
the list is written next to it. Attach both to the GitHub release v<version>: without the list on the latest release, no installed copy
finds the update. Needs nothing but Python."""
from __future__ import annotations

import html
import re
import subprocess
import sys
from email.utils import formatdate
from pathlib import Path
from xml.sax.saxutils import quoteattr

HERE = Path(__file__).resolve().parent
DOWNLOADS = "https://github.com/pratiman-de/GelScribe/releases/download/v{version}/GelScribe-Setup.exe"
#: what the installer is started with: a progress window only, and GelScribe opens again (the [Run] part of GelScribe.iss)
INSTALLER_ARGUMENTS = "/SILENT /SP- /UPDATE=1"


def version_of(package: Path) -> str:
    return re.search(r'^__version__ = "([^"]+)"', (package / "__init__.py").read_text(encoding="utf-8"), re.M).group(1)


def notes_html(markdown: str) -> str:
    """The headings, lists, bold text, code and links of the release notes: WinSparkle shows a web page."""
    def words(s: str) -> str:
        s = html.escape(s, quote=False)
        s = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+)\)", r'<a href="\2">\1</a>', s)
        s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
        return re.sub(r"`([^`]+)`", r"<code>\1</code>", s)
    out, item = [], False
    for line in markdown.splitlines():
        text = line.strip()
        bullet = re.match(r"[-*] +(.*)", text)
        if item and not bullet:
            out.append("</ul>")
        if bullet and not item:
            out.append("<ul>")
        item = bool(bullet)
        heading = re.match(r"#+ +(.*)", text)
        if bullet:
            out.append(f"<li>{words(bullet.group(1))}</li>")
        elif heading:
            out.append(f"<h3>{words(heading.group(1))}</h3>")
        elif text:
            out.append(f"<p>{words(text)}</p>")
    if item:
        out.append("</ul>")
    style = "body{font:14px 'Segoe UI',sans-serif;margin:12px}h3{margin:14px 0 4px}ul{margin:0;padding-left:20px}li{margin:4px 0}"
    return f'<!DOCTYPE html><html><head><meta charset="utf-8"><style>{style}</style></head><body>' + "\n".join(out) + "</body></html>"


def feed(version: str, notes: str, url: str, signature: str, length: int) -> str:
    page = notes_html(notes).replace("]]>", "]]&gt;")
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>GelScribe</title>
    <item>
      <title>GelScribe {version}</title>
      <pubDate>{formatdate()}</pubDate>
      <sparkle:version>{version}</sparkle:version>
      <description><![CDATA[{page}]]></description>
      <enclosure url={quoteattr(url)} sparkle:os="windows-x64" sparkle:installerArguments={quoteattr(INSTALLER_ARGUMENTS)}
                 sparkle:edSignature={quoteattr(signature)} length="{length}" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
"""


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    if missing := [a for a in argv if not Path(a).is_file()]:
        print("There is no file " + " and no file ".join(missing), file=sys.stderr)
        return 2
    if Path(argv[1]).name != "GelScribe-Setup.exe":   # GelScribe.exe alone doesn't run without the files next to it
        print(f"{argv[1]} isn't the installer. That one is python\\dist\\GelScribe-Setup.exe on the PC.", file=sys.stderr)
        return 2
    notes, setup = Path(argv[0]), Path(argv[1]).resolve()
    version = version_of(HERE.parent / "gelscribe")
    key_file = HERE.parent / "gelscribe" / "app" / "resources" / "update-key.txt"
    tools = HERE.parent.parent / "mac" / ".build" / "artifacts" / "sparkle" / "Sparkle" / "bin"
    if not key_file.is_file():
        print("There is no update key yet. Run mac/Tools/make-update-key.sh once, then build the installer again.", file=sys.stderr)
        return 1
    if subprocess.run([tools / "generate_keys", "-p"], capture_output=True, text=True).stdout.strip() != key_file.read_text().strip():
        print("The key in this Mac's keychain isn't GelScribe's update key, so no copy would take the update.", file=sys.stderr)
        return 1
    if version.encode("utf-16le") not in setup.read_bytes():
        print(f"{setup.name} doesn't say it is version {version}. Is it the installer of an older version?", file=sys.stderr)
        return 1
    signed = subprocess.run([tools / "sign_update", "-p", setup], capture_output=True, text=True)
    if signed.returncode or len(signed.stdout.strip()) != 88:
        print(f"The installer couldn't be signed: {signed.stderr or signed.stdout}", file=sys.stderr)
        return 1
    out = setup.with_name("appcast-windows.xml")
    out.write_text(feed(version, notes.read_text(encoding="utf-8"), DOWNLOADS.format(version=version), signed.stdout.strip(),
                        setup.stat().st_size), encoding="utf-8", newline="\n")
    print(f"Attach these to release v{version}:\n  {setup}\n  {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
