#!/bin/bash
# Makes the key GelScribe's updates are signed with. Run it once, on the Mac the releases are made on. The private half stays in
# this Mac's login keychain ("Private key for signing Sparkle updates"); the public half goes into Resources/update-key.txt and
# into the Python version (gelscribe/app/resources/update-key.txt), and from there into every app. Running it again changes nothing: it finds the key that is there.
# Keep a copy of the private half somewhere safe, for example in a password manager:
#   .build/artifacts/sparkle/Sparkle/bin/generate_keys -x update-key.private
# (then delete that file). Without it no copy of GelScribe that is already out there can be updated.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_keys"
[ -x "$TOOL" ] || (cd "$ROOT" && swift package resolve)
"$TOOL" > /dev/null
KEY="$("$TOOL" -p)"
FILE="$ROOT/Resources/update-key.txt"
if [ -s "$FILE" ] && [ "$(tr -d '[:space:]' < "$FILE")" != "$KEY" ]; then
  echo "$FILE has another key than this Mac's keychain. Copies already released only take updates signed with the one in the file." >&2
  exit 1
fi
echo "$KEY" > "$FILE"
echo "$KEY" > "$ROOT/../python/gelscribe/app/resources/update-key.txt"
echo "The public key is in $FILE and in the Python version's resources."
