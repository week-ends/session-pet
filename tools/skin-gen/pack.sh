#!/bin/bash
set -euo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
SRC="$D/../../store-src"
APP="$HOME/Applications/SessionPet.app/Contents/MacOS/SessionPet"
SNAP="${1:-}"
for dir in "$SRC"/*/; do
  id="$(basename "$dir")"
  [ "$id" = "out" ] && continue
  rm -f "$SRC/out/$id.sessionpet-skin"
  ditto -c -k --norsrc --noextattr --keepParent "$dir" "$SRC/out/$id.sessionpet-skin"
  res="$("$APP" --import-skin-file "$SRC/out/$id.sessionpet-skin")"
  echo "$id: $res"
  imp="$(echo "$res" | sed -n 's/^가져옴 id=\(.*\) 이름=.*/\1/p')"
  if [ -n "$SNAP" ] && [ "$id" = "$SNAP" ]; then
    "$APP" --snapshot-skin-states "$imp" "${TMPDIR:-/tmp}/snap-$id.png" || true
  fi
  "$APP" --delete-skin "$imp"
done
"$APP" --list-skins
