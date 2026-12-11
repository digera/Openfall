# Compile the Vulkan backend's shaders to SPIR-V in OutDir. Mirrors compile.sh.
#
#   GLSLANG   glslangValidator (default: $env:VULKAN_SDK\Bin, else on PATH)
#
# Usage: shaders\vk\compile.ps1 -OutDir <dir>
param([Parameter(Mandatory = $true)][string]$OutDir)
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path

$Glslang = $env:GLSLANG
if (-not $Glslang) { $Glslang = [Environment]::GetEnvironmentVariable("GLSLANG", "User") }
if (-not $Glslang) {
    $sdk = if ($env:VULKAN_SDK) { Join-Path (Join-Path $env:VULKAN_SDK "Bin") "glslangValidator.exe" } else { "" }
    $Glslang = if ($sdk -and (Test-Path $sdk)) { $sdk } else { "glslangValidator" }
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function Compile([string]$Src, [string]$Name, [string[]]$Extra = @()) {
    & $Glslang -V --quiet "-I$Here" --auto-map-locations @Extra -o (Join-Path $OutDir $Name) $Src
    if ($LASTEXITCODE -ne 0) { throw "glslangValidator failed on $Src" }
}
# The reference ray tracer: shaders/scene.glsl, a fragment shader.
Compile (Join-Path $Here "../scene.glsl") "scene_ref.frag.spv" @("-S", "frag")
Compile (Join-Path $Here "scene_ref.vert") "scene_ref.vert.spv"
Compile (Join-Path $Here "hud.vert") "hud.vert.spv"
Compile (Join-Path $Here "hud.frag") "hud.frag.spv"
# The tower bake: a compute shader that writes the 3D texture the scene marches.
Compile (Join-Path $Here "tower_bake.comp") "tower_bake.comp.spv"
