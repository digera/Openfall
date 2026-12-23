#!/usr/bin/env bash
# The browser build, into bin/web: the client and a practice server as
# WebAssembly, the page, and the two JS runtimes Odin ships. Serve that folder
# over HTTP(S) to play; WebGPU needs a secure context, which localhost is.
#
#   ODIN_BIN     compiler (default: $ODIN_ROOT/odin, else odin on PATH)
#   GLSLANG      glslangValidator (default: on PATH)
#   NAGA         naga (default: on PATH; cargo install naga-cli --version 29.0.3)
#   BUILD_FLAGS  Odin flags (default: -o:speed)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"
OUT="bin/web"
STAGE="bin/web_src"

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
ODIN_HOME="$(cd "$(dirname "$ODIN_BIN")" && pwd)"

rm -rf "$STAGE" "$OUT"
mkdir -p "$STAGE/server" "$STAGE/client" "$STAGE/game/sfx" "$OUT"
cp src/*.odin src/server/*.odin "$STAGE/server/"
cp src/*.odin src/client/*.odin src/client/web/*.odin "$STAGE/client/"
shaders/web/compile.sh "$STAGE/client/wgsl"

# The sound scripts, on the browser's stand-in for miniaudio.
cp sfx/*.odin "$STAGE/game/sfx/"
cp -r web/miniaudio "$STAGE/game/"

# The typefaces and the text engine that draws them.
cp -r assets third_party "$STAGE/game/"
sed -i 's#"vendor:miniaudio"#"game:miniaudio"#' "$STAGE"/game/sfx/*.odin "$STAGE/client/client_audio.odin"

# The page makes the memory (web/openfall.js), 64 MiB to start. The simulation
# passes whole worlds by value, so the stack is far past the linker's default.
link="--export-table --import-memory --initial-memory=67108864 --max-memory=2147483648 -z stack-size=8388608"
build() {
	# shellcheck disable=SC2086
	"$ODIN_BIN" build "$STAGE/$1" -target:js_wasm32 -out:"$OUT/$2" \
		-collection:game="$STAGE/game" -extra-linker-flags:"$link" ${BUILD_FLAGS:--o:speed}
}
build server server.wasm &
server_job=$!
build client openfall.wasm
wait "$server_job"

cp web/index.html web/openfall.js web/server_worker.js LICENSE "$OUT/"
mkdir -p "$OUT/licenses"
cp assets/fonts/OFL-*.txt "$OUT/licenses/"
cp third_party/runa/LICENSE "$OUT/licenses/Runa.txt"
cp "$ODIN_HOME/core/sys/wasm/js/odin.js" "$ODIN_HOME/vendor/wgpu/wgpu.js" "$OUT/"
rm -rf "$STAGE"
echo "Built $OUT"
