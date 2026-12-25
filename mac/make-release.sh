#!/bin/bash
# Makes what a GitHub release of the Mac app needs: ./make-release.sh NOTES.md
# Builds the app (the version is set in make-app.sh), puts it into GelScribe.dmg, signs that with the update key and writes
# appcast.xml, the list Sparkle reads. Both go into ../Release/<version>/. Attach both to the release, tagged v<version>:
# without appcast.xml on the latest release, no copy of GelScribe finds the update.
# macOS asks once whether sign_update may use the key in the keychain.
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
NOTES="$1"
BIN="$ROOT/.build/artifacts/sparkle/Sparkle/bin"
KEY_FILE="${GELSCRIBE_KEY_FILE:-$ROOT/Resources/update-key.txt}"
export GELSCRIBE_KEY_FILE="$KEY_FILE" GELSCRIBE_APP="${GELSCRIBE_APP:-$ROOT/GelScribe.app}"
APP="$GELSCRIBE_APP"
# (for a trial with another key: GELSCRIBE_PRIVATE_KEY_FILE)
SIGN_WITH=()
[ -n "$GELSCRIBE_PRIVATE_KEY_FILE" ] && SIGN_WITH=(--ed-key-file "$GELSCRIBE_PRIVATE_KEY_FILE")

[ -s "$NOTES" ] || { echo "usage: ./make-release.sh NOTES.md   (what's new, in Markdown)" >&2; exit 2; }
grep -q ']]>' "$NOTES" && { echo "$NOTES contains ]]>, which can't go into the list." >&2; exit 2; }
[ -s "$KEY_FILE" ] || { echo "There is no update key yet. Run Tools/make-update-key.sh once." >&2; exit 1; }

"$ROOT/make-app.sh"
if [ -z "$GELSCRIBE_PRIVATE_KEY_FILE" ] && [ "$("$BIN/generate_keys" -p)" != "$(tr -d '[:space:]' < "$KEY_FILE")" ]; then
  echo "The key in this Mac's keychain isn't the one in $KEY_FILE, so no copy would take the update." >&2
  exit 1
fi
value() { plutil -extract "$1" raw "$APP/Contents/Info.plist"; }
VERSION="$(value CFBundleShortVersionString)"
OUT="${GELSCRIBE_OUT:-$ROOT/../Release/$VERSION}"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$OUT"
cp -R "$APP" "$STAGE/GelScribe.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT/GelScribe.dmg"
hdiutil create -quiet -volname GelScribe -srcfolder "$STAGE" -format ULFO "$OUT/GelScribe.dmg"
SIGNED="$("$BIN/sign_update" ${SIGN_WITH[@]+"${SIGN_WITH[@]}"} "$OUT/GelScribe.dmg")"   # sparkle:edSignature="…" length="…"
case "$SIGNED" in *edSignature=*length=*) ;; *) echo "sign_update gave no signature: $SIGNED" >&2; exit 1;; esac

cat > "$OUT/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>GelScribe</title>
    <item>
      <title>GelScribe $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$(value CFBundleVersion)</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(value LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <description sparkle:format="markdown"><![CDATA[
$(cat "$NOTES")
]]></description>
      <enclosure url="${GELSCRIBE_DOWNLOADS:-https://github.com/pratiman-de/GelScribe/releases/download/v$VERSION}/GelScribe.dmg" type="application/octet-stream" $SIGNED/>
    </item>
  </channel>
</rss>
XML
xmllint --noout "$OUT/appcast.xml"
echo "ready to attach to release v$VERSION:"
ls -lh "$OUT/GelScribe.dmg" "$OUT/appcast.xml" | awk '{print "  " $5 "  " $NF}'
