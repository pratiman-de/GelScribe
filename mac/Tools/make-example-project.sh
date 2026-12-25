#!/bin/bash
# Makes Resources/Example.gelscribe, the project File › Open Example opens a copy of, from the invented scan docs/example-blot.png
# (see docs/make-examples.py: no part of it comes from a real gel).
#   Tools/make-example-project.sh [PATH OF THE gelscribe TOOL]
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="${1:-$ROOT/.build/release/gelscribe}"
WORK="$(mktemp -d)"
P="$WORK/Example.gelscribe"
"$TOOL" new "$ROOT/../docs/example-blot.png" -o "$P"
"$TOOL" edit "$P" --strict off --rotate 2.4
"$TOOL" edit "$P" --crop 135,185,1697,1075
"$TOOL" edit "$P" --auto-lanes 12 --labels "µM: |0{L|P}|10{L|P}|25{L|P}|50{L|P}|100{L|P}|200{P}" \
  --preset thermo-pageruler-prestained --system bt-4-12-mes
"$TOOL" edit "$P" --find-ladder 1 --title "Protein X" --name "Protein X@610:arrow"
# what the tool has no option for: Auto's display range, and the ladder sizes confirmed (they are right for this scan)
/usr/bin/python3 - "$P/project.json" <<'PY'
import json, sys
f = sys.argv[1]
p = json.load(open(f))
p["display"]["black"], p["display"]["white"] = 19 / 255, 224 / 255
for b in p["ladder"]["bands"]: b.pop("auto", None)
json.dump(p, open(f, "w"), indent=2, ensure_ascii=False, sort_keys=True)
PY
"$TOOL" verify "$P"
[ -n "$KEEP" ] && { cp -R "$P" "$KEEP"; exit; }
rm -rf "$ROOT/Resources/Example.gelscribe"
cp -R "$P" "$ROOT/Resources/Example.gelscribe"
