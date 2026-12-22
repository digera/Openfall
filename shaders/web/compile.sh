#!/usr/bin/env bash
# Translate the client's shaders to WGSL in OUT_DIR, where src/client/web #loads
# them from. They are the Vulkan backend's own GLSL (shaders/scene.glsl and
# shaders/vk), compiled with WEB defined and then converted by naga, so there is
# one copy of every shader.
#
#   GLSLANG   glslangValidator (default: on PATH)
#   NAGA      naga (default: on PATH; cargo install naga-cli --version 29.0.3)
#
# Usage: shaders/web/compile.sh OUT_DIR
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VK="$HERE/../vk"
OUT="${1:?usage: compile.sh OUT_DIR}"
GLSLANG="${GLSLANG:-glslangValidator}"
NAGA="${NAGA:-naga}"
mkdir -p "$OUT"

# naga flips clip-space y for WebGPU, whose y points up where Vulkan's points
# down, so the vertex shaders need no change of their own.
compile() {
	local spv="$OUT/$2.spv"
	"$GLSLANG" -V --quiet -DWEB=1 -I"$VK" --auto-map-locations "${@:3}" -o "$spv" "$1"
	"$NAGA" --input-kind spv "$spv" "$OUT/$2.wgsl"
	rm "$spv"
}
compile "$HERE/../scene.glsl"  scene_ref.frag -S frag
compile "$VK/scene_ref.vert"   scene_ref.vert
compile "$VK/hud.vert"         hud.vert
compile "$VK/hud.frag"         hud.frag
compile "$VK/tower_bake.comp"  tower_bake.comp
