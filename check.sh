#!/usr/bin/env bash
# Type-check the server, graphical client and headless test client without
# linking. Mirrors check.ps1.
#
#   ODIN_BIN     compiler (default: $ODIN_ROOT/odin, else odin on PATH)
#   ODIN_TARGET  cross-check for another platform, e.g. linux_arm64
#   GLSLANG      glslangValidator (default: on PATH), for the client's shaders
#
# Each target is the shared game code in src/*.odin plus its own folders:
#   server       src/server
#   client       src/client, src/client/vk     (needs glslangValidator)
#   testclient   src/test_client
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$ROOT/src"
STAGE="${TMPDIR:-/tmp}/openfall_check"

if [ -z "${ODIN_BIN:-}" ]; then
	if [ -n "${ODIN_ROOT:-}" ]; then
		ODIN_BIN="$ODIN_ROOT/odin"
	else
		ODIN_BIN="$(command -v odin || true)"
	fi
fi
if [ -z "$ODIN_BIN" ] || [ ! -x "$ODIN_BIN" ]; then
	echo "Odin compiler not found; set ODIN_BIN or ODIN_ROOT" >&2
	exit 1
fi

target_args=()
if [ -n "${ODIN_TARGET:-}" ]; then
	target_args+=(-target:"$ODIN_TARGET")
fi

stage() {
	local dest=$1
	shift
	rm -rf "$dest"
	mkdir -p "$dest"
	cp "$SRC"/*.odin "$dest/"
	local dir
	for dir in "$@"; do
		cp "$SRC/$dir"/*.odin "$dest/"
	done
}

fail=0

echo ">> Checking headless server..."
stage "$STAGE/server" server
"$ODIN_BIN" check "$STAGE/server" "${target_args[@]}" || fail=1

echo ">> Checking graphical client..."
if command -v "${GLSLANG:-glslangValidator}" >/dev/null; then
	stage "$STAGE/client" client client/vk
	"$ROOT/shaders/vk/compile.sh" "$STAGE/client/spv"
	"$ODIN_BIN" check "$STAGE/client" "${target_args[@]}" -collection:game="$ROOT" || fail=1
else
	echo "   glslangValidator not found; cannot check it (apt install glslang-tools)"
	fail=1
fi

echo ">> Checking headless test client..."
stage "$STAGE/testclient" test_client
"$ODIN_BIN" check "$STAGE/testclient" "${target_args[@]}" || fail=1

if [ "$fail" -eq 0 ]; then
	echo ">> OK"
else
	echo ">> FAILED"
	exit 1
fi
