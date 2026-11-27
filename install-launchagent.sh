#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "${1:-}" in
install) exec "$ROOT/install.sh" ;;
uninstall) exec "$ROOT/uninstall.sh" ;;
status) launchctl print "gui/$(id -u)/io.github.week-ends.sessionpet" | grep -E "state =|pid =|last exit" ;;
*)
    echo "사용법: $0 install|uninstall|status (install.sh, uninstall.sh 와 같음)" >&2
    exit 1
    ;;
esac
