#!/usr/bin/env bash
# Movement tests: wall running, sliding, air jumps, the camera, prediction
# replay, and the server's input queue. The same three runs run_wallrun.ps1
# makes by default; the course builds and their options are only in that one.
# The last run links Box3D, so unlike check.sh this needs a working linker.
#   ODIN_BIN   compiler (default: $ODIN_ROOT/odin, else odin on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ODIN_BIN="${ODIN_BIN:-${ODIN_ROOT:+$ODIN_ROOT/odin}}"
ODIN_BIN="${ODIN_BIN:-odin}"

STAGE="$ROOT/bin/wallrun-tests"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$ROOT"/src/*.odin "$STAGE/"
for name in wallrun slide movement_replay vertical_movement wall_entry \
	remote_movement movement_camera movement_stress wall_bend wall_identity \
	ore_wallrun ore_transition ore_input ore_chain movement_correction \
	camera_corner camera_ore camera_floor movement_cycle air_jump; do
	cp "$ROOT/tests/${name}_tests.odin" "$STAGE/"
done
# Most of the suite isolates wall and ground jumps, so it runs without the
# extra air jump; the second run is the air jump's own tests.
"$ODIN_BIN" run "$STAGE" -out:"$ROOT/bin/wallrun-tests.exe" -define:AIR_JUMP_COUNT=0 -o:minimal
"$ODIN_BIN" run "$STAGE" -out:"$ROOT/bin/air-jump-tests.exe" -define:AIR_JUMP_TESTS=true -o:minimal

# The real server input queue, with redundant lossy input.
STAGE="$ROOT/bin/server-movement-input-tests"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$ROOT"/src/*.odin "$ROOT"/src/server/*.odin "$ROOT/tests/server_movement_input_tests.odin" "$STAGE/"
# Its own main, not the server's.
rm -f "$STAGE"/main_server*.odin
"$ODIN_BIN" run "$STAGE" -out:"$ROOT/bin/server-movement-input-tests.exe" \
	-define:AIR_JUMP_COUNT=0 -define:WALLRUN_COURSE=true -define:WALLRUN_GEOMETRY_DEMO=6 \
	-define:WALLRUN_ORE_FAST_DEMO=true -o:minimal
