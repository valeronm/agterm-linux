#!/usr/bin/env bash
# Build and launch agterm-linux (the GTK4/libadwaita port).
# Requires the mise toolchain and a built libghostty in agterm-linux/vendor/
# (run scripts/setup-linux.sh once).
set -euo pipefail
cd "$(dirname "$0")/.."

mise where swift >/dev/null || { echo "swift not found; run mise install" >&2; exit 1; }
eval "$(mise env -s bash)"

# Point the dev build at the vendored ghostty resources (shell-integration + sibling terminfo) so
# GHOSTTY_RESOURCES_DIR resolves to them (else the resolver falls back to a system/installed dir).
export AGTERM_GHOSTTY_RESOURCES="$(pwd)/agterm-linux/vendor/ghostty/share/ghostty"

cd agterm-linux
swift build "$@"
exec ./.build/debug/AgtermLinux
