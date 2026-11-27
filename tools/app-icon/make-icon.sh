#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/packaging"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PET="$ROOT/Sources/SessionPet/PetCharacter.swift"
END="$(grep -n '상태별 프레임을 한 번만' "$PET" | head -1 | cut -d: -f1)"
if [ -z "$END" ]; then
    echo "PetCharacter.swift 에서 캐릭터 그리기 구간의 끝을 찾지 못했습니다." >&2
    exit 1
fi
head -n "$((END - 1))" "$PET" > "$WORK/PetCharacter.swift"
printf 'enum SessionState { case idle, working, waiting }\n' > "$WORK/SessionState.swift"
cp "$ROOT/tools/app-icon/main.swift" "$WORK/main.swift"
swiftc -O -o "$WORK/make-icon-art" "$WORK/main.swift" "$WORK/PetCharacter.swift" "$WORK/SessionState.swift"

mkdir -p "$OUT"
"$WORK/make-icon-art" "$OUT/AppIcon.png" >/dev/null

SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$OUT/AppIcon.png" --out "$SET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$OUT/AppIcon.png" --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT/AppIcon.icns"
echo "아이콘 생성 완료: $OUT/AppIcon.png, $OUT/AppIcon.icns"
