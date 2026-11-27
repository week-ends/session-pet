#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${STORE_SRC:-$ROOT/store-src}"
OUT="${STORE_OUT:-$ROOT/dist/store}"
KEY="${STORE_KEY:-$HOME/.config/sessionpet/update-signing.key}"
BIN="$ROOT/build/SessionPet.app/Contents/MacOS/SessionPet"
META="$SRC/meta.json"
COLLECTIONS="$SRC/collections.json"
KINDS="$SRC/kinds.json"
CHARACTERS="$SRC/characters.json"
PRIVATE_PATTERN='kirby|nonoka|local-skin-src'

drop_out() {
    if [ -d "$OUT" ]; then rm -r "$OUT"; fi
}

[ -x "$BIN" ] || { echo "앱이 빌드돼 있지 않습니다. ./build.sh 를 먼저 실행하세요." >&2; exit 1; }
[ -f "$KEY" ] || { echo "서명 비밀키($KEY)가 없어 상점 목록을 서명할 수 없습니다." >&2; exit 1; }
[ -f "$META" ] || { echo "$META 가 없습니다." >&2; exit 1; }
[ -d "$SRC/out" ] || { echo "$SRC/out 폴더가 없습니다." >&2; exit 1; }

shopt -s nullglob
SKINS=("$SRC"/out/*.sessionpet-skin)
[ "${#SKINS[@]}" -gt 0 ] || { echo "$SRC/out 에 .sessionpet-skin 파일이 없습니다." >&2; exit 1; }

for f in "${SKINS[@]}" "$SRC"/out/*.png; do
    if basename "$f" | grep -Eiq "$PRIVATE_PATTERN"; then
        echo "개인 스킨 이름이 들어간 파일이라 중단합니다: $f" >&2
        exit 1
    fi
done
if grep -Eiq "$PRIVATE_PATTERN" "$META"; then
    echo "meta.json 에 개인 스킨 이름이 들어 있어 중단합니다: $META" >&2
    exit 1
fi
COLLECTION_ARGS=()
if [ -f "$COLLECTIONS" ]; then
    if grep -Eiq "$PRIVATE_PATTERN" "$COLLECTIONS"; then
        echo "collections.json 에 개인 스킨 이름이 들어 있어 중단합니다: $COLLECTIONS" >&2
        exit 1
    fi
    if ! "$BIN" --validate-skin-collections "$COLLECTIONS" "$SRC/out"; then
        echo "collections.json 검사에 실패해 중단합니다: $COLLECTIONS" >&2
        exit 1
    fi
    COLLECTION_ARGS=(--collections "$COLLECTIONS")
fi
KIND_ARGS=()
if [ -f "$KINDS" ]; then
    if grep -Eiq "$PRIVATE_PATTERN" "$KINDS"; then
        echo "kinds.json 에 개인 스킨 이름이 들어 있어 중단합니다: $KINDS" >&2
        exit 1
    fi
    KIND_ARGS=(--kinds "$KINDS")
fi
for f in "${SKINS[@]}"; do
    if zipinfo -1 "$f" | grep -Eiq "$PRIVATE_PATTERN"; then
        echo "스킨 파일 안에 개인 스킨 이름이 들어 있어 중단합니다: $f" >&2
        exit 1
    fi
    if unzip -p "$f" '*/skin.json' 2>/dev/null | grep -Eiq "$PRIVATE_PATTERN"; then
        echo "스킨 파일의 skin.json 에 개인 스킨 이름이 들어 있어 중단합니다: $f" >&2
        exit 1
    fi
done
"$BIN" --lint-skin-cells "${SKINS[@]}" || true

drop_out
mkdir -p "$OUT"
for f in "${SKINS[@]}"; do
    id="$(basename "$f" .sessionpet-skin)"
    if [ ! -f "$SRC/out/$id.png" ]; then
        echo "$id.png 미리보기가 없습니다." >&2
        drop_out
        exit 1
    fi
    cp "$f" "$SRC/out/$id.png" "$OUT/"
done

CHARACTER_ARGS=()
if [ -f "$CHARACTERS" ]; then
    if grep -Eiq "$PRIVATE_PATTERN" "$CHARACTERS"; then
        echo "characters.json 에 개인 스킨 이름이 들어 있어 중단합니다: $CHARACTERS" >&2
        exit 1
    fi
    CHARACTER_ARGS=(--characters "$CHARACTERS")
fi

if ! "$BIN" --make-skin-index "$OUT" "$OUT/index.json" --meta "$META" --key "$KEY" ${COLLECTION_ARGS[@]+"${COLLECTION_ARGS[@]}"} ${KIND_ARGS[@]+"${KIND_ARGS[@]}"} ${CHARACTER_ARGS[@]+"${CHARACTER_ARGS[@]}"}; then
    drop_out
    exit 1
fi

if grep -Eiq "$PRIVATE_PATTERN" "$OUT/index.json"; then
    echo "index.json 에 개인 스킨 이름이 들어 있어 결과를 지웁니다." >&2
    drop_out
    exit 1
fi

SKIN_COUNT="${#SKINS[@]}"
ANIMATED_COUNT="$(grep -o '"animated"' "$OUT/index.json" | wc -l | tr -d ' ')"
if [ "$ANIMATED_COUNT" -ne "$SKIN_COUNT" ]; then
    echo "index.json 의 animated 항목 수($ANIMATED_COUNT)가 스킨 수($SKIN_COUNT)와 달라 결과를 지웁니다." >&2
    drop_out
    exit 1
fi

echo ""
echo "GitHub Release(week-ends/session-pet-skins) 태그 skins 에 올릴 파일:"
for f in "$OUT/index.json" "$OUT/index.json.sig" "$OUT"/*.sessionpet-skin "$OUT"/*.png; do
    echo "  $f"
done
echo ""
echo "기준 주소: https://github.com/week-ends/session-pet-skins/releases/download/skins/"
