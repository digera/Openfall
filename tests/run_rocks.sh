#!/usr/bin/env bash
# Rock physics, vacuum, crusher and rock packet tests (tests/rock_tests.odin).
# Links Box3D, so unlike check.sh this needs a working linker.
#   ODIN_BIN   compiler (default: $ODIN_ROOT/odin, else odin on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ODIN_BIN="${ODIN_BIN:-${ODIN_ROOT:+$ODIN_ROOT/odin}}"
ODIN_BIN="${ODIN_BIN:-odin}"
STAGE="$ROOT/bin/rock-tests"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$ROOT"/src/*.odin "$ROOT"/src/server/*.odin "$ROOT/tests/rock_tests.odin" "$STAGE/"
# Its own main, not the server's.
rm -f "$STAGE"/main_server*.odin
"$ODIN_BIN" run "$STAGE" -out:"$ROOT/bin/rock-tests.exe" -o:speed
