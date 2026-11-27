#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swift >/dev/null 2>&1; then
    echo "Xcode Command Line Tools 가 필요합니다." >&2
    echo "터미널에서 xcode-select --install 을 실행해 설치한 뒤 ./install.sh 를 다시 실행하세요." >&2
    exit 1
fi

"$ROOT/build.sh"
"$ROOT/install-app.sh" "$@" "$ROOT/build/SessionPet.app"
