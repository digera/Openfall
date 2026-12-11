#!/usr/bin/env bash
# Compile the Vulkan backend's shaders to SPIR-V in OUT_DIR, where
# src/client/vk #loads them from. The reference ray tracer is
# shaders/scene.glsl, a fragment shader.
#
#   GLSLANG   glslangValidator (default: on PATH)
#
# Usage: shaders/vk/compile.sh OUT_DIR
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:?usage: compile.sh OUT_DIR}"
GLSLANG="${GLSLANG:-glslangValidator}"
mkdir -p "$OUT"

compile() {
	"$GLSLANG" -V --quiet -I"$HERE" --auto-map-locations "${@:3}" -o "$OUT/$2" "$1"
}
compile "$HERE/../scene.glsl"      scene_ref.frag.spv -S frag
compile "$HERE/scene_ref.vert"     scene_ref.vert.spv
compile "$HERE/hud.vert"           hud.vert.spv
compile "$HERE/hud.frag"           hud.frag.spv
# The tower bake: a compute shader that writes the 3D texture the scene marches.
compile "$HERE/tower_bake.comp"    tower_bake.comp.spv
