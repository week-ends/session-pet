#!/bin/bash
set -euo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
B="${TMPDIR:-/tmp}/skin-gen-build"
mkdir -p "$B"
swiftc -O "$D/Lib.swift" "$D/SkinsA.swift" "$D/SkinsB.swift" "$D/SkinsC.swift" "$D/main.swift" -o "$B/skin-gen"
"$B/skin-gen" "$@"
