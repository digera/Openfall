#!/usr/bin/env bash
# Screen tile bounds against the scene shader's reaches (tests/tile_tests.odin).
# Links the client's miniaudio, so unlike check.sh this needs a working linker.
#   ODIN_BIN   compiler (default: $ODIN_ROOT/odin, else odin on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ODIN_BIN="${ODIN_BIN:-${ODIN_ROOT:+$ODIN_ROOT/odin}}"
ODIN_BIN="${ODIN_BIN:-odin}"
STAGE="$ROOT/bin/tile-tests"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$ROOT"/src/*.odin "$ROOT"/src/client/*.odin "$ROOT/tests/tile_tests.odin" "$ROOT/shaders/scene.glsl" "$STAGE/"
"$ODIN_BIN" run "$STAGE" -out:"$ROOT/bin/tile-tests.exe" -collection:game="$ROOT" -o:speed
