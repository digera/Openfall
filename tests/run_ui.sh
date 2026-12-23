#!/usr/bin/env bash
# Interface layout and hit feedback tests (tests/ui_tests.odin). No window or GPU.
#   ODIN_BIN   compiler (default: $ODIN_ROOT/odin, else odin on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ODIN_BIN="${ODIN_BIN:-${ODIN_ROOT:+$ODIN_ROOT/odin}}"
ODIN_BIN="${ODIN_BIN:-odin}"
STAGE="$ROOT/bin/ui-tests"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$ROOT"/src/*.odin "$ROOT"/src/client/*.odin "$ROOT/tests/ui_tests.odin" "$ROOT/tests/ui_states.odin" "$STAGE/"
# One thread: the tests share the client's globals.
"$ODIN_BIN" test "$STAGE" -out:"$ROOT/bin/ui-tests.exe" -collection:game="$ROOT" -define:UI_AUDIT=true -define:ODIN_TEST_THREADS=1 -o:speed
