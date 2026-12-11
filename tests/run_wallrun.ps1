param([switch]$BuildGame, [switch]$Autoplay, [switch]$Tunnel, [switch]$SlideCycle, [switch]$CycleBuffer, [switch]$RemoteGaps, [switch]$BendInput, [switch]$BendJump, [switch]$StaleOwner, [switch]$OwnerCorrection, [switch]$OccludedCorrection, [switch]$CameraClearance, [switch]$OreBreak, [switch]$OreFast, [switch]$OreSeam, [switch]$OreReverse, [switch]$OreInput, [switch]$OreChain, [switch]$OreChainBuffer,
    [switch]$AirJumpOnly, [ValidateRange(0,255)][int]$AirJumps=1,
    [ValidateSet('NextTick','LastGrace','Expired','Immediate')][string]$OreJumpTiming='NextTick',
    [ValidateSet('None','Angle','Short','Corner','Bend','Segments','Ore')][string]$Geometry='None')
$ErrorActionPreference = 'Stop'
# Existing autoplay routes isolate wall/ground buffering. Manual courses and
# the focused air-jump run use the production one-extra-jump profile.
if ($Autoplay -and -not $AirJumpOnly -and -not $PSBoundParameters.ContainsKey('AirJumps')) { $AirJumps=0 }
if ($Geometry -ne 'None' -and $Tunnel) { throw '-Geometry cannot be combined with -Tunnel' }
if ($SlideCycle -and ($Geometry -ne 'None' -or $Tunnel -or $OwnerCorrection -or $StaleOwner -or $CameraClearance)) { throw '-SlideCycle requires the plain course and cannot combine with other owner/camera fixtures' }
if ($CycleBuffer -and (-not $SlideCycle -or -not $Autoplay)) { throw '-CycleBuffer requires -SlideCycle -Autoplay' }
if ($RemoteGaps -and -not $Autoplay) { throw '-RemoteGaps requires -Autoplay' }
if ($StaleOwner -and -not $Autoplay) { throw '-StaleOwner requires -Autoplay' }
if ($OwnerCorrection -and (-not $Autoplay -or $Geometry -ne 'None' -or $Tunnel -or $StaleOwner)) { throw '-OwnerCorrection requires corridor -Autoplay and cannot combine with -StaleOwner' }
if ($CameraClearance -and (-not $Autoplay -or $Geometry -ne 'None' -or $Tunnel)) { throw '-CameraClearance requires corridor -Autoplay' }
if ($OccludedCorrection -and (-not $OwnerCorrection -or $CameraClearance)) { throw '-OccludedCorrection requires -OwnerCorrection and cannot combine with -CameraClearance' }
if ($BendInput -and (-not $Autoplay -or $Geometry -ne 'Bend')) { throw '-BendInput requires -Autoplay -Geometry Bend' }
if ($BendJump -and (-not $Autoplay -or $Geometry -ne 'Bend')) { throw '-BendJump requires -Autoplay -Geometry Bend' }
if ($BendInput -and $BendJump) { throw 'Choose either -BendInput or -BendJump' }
if ($OreBreak -and (-not $Autoplay -or $Geometry -ne 'Ore')) { throw '-OreBreak requires -Autoplay -Geometry Ore' }
if ($OreFast -and (-not $Autoplay -or $Geometry -ne 'Ore' -or $OreBreak)) { throw '-OreFast requires -Autoplay -Geometry Ore and cannot be combined with -OreBreak' }
if ($OreSeam -and ($Geometry -ne 'Ore' -or $OreBreak)) { throw '-OreSeam requires -Geometry Ore and cannot be combined with -OreBreak' }
if ($OreReverse -and -not $OreSeam) { throw '-OreReverse requires -OreSeam' }
if ($OreInput -and (-not $Autoplay -or $Geometry -ne 'Ore' -or $OreBreak -or $OreSeam)) { throw '-OreInput requires -Autoplay -Geometry Ore and cannot combine with -OreBreak or -OreSeam' }
if ($OreJumpTiming -ne 'NextTick' -and -not $OreInput) { throw '-OreJumpTiming requires -OreInput' }
if ($OreChain -and ($Geometry -ne 'Ore' -or $OreBreak -or $OreSeam -or $OreFast -or $OreInput)) { throw '-OreChain requires -Geometry Ore and cannot combine with other ore variants' }
if ($OreChainBuffer -and (-not $Autoplay -or -not $OreChain)) { throw '-OreChainBuffer requires -Autoplay -OreChain' }
$OreJumpTimingId=@{NextTick=0;LastGrace=1;Expired=2;Immediate=3}[$OreJumpTiming]
$GeometryId=@{None=0;Angle=1;Short=2;Corner=3;Bend=4;Segments=5;Ore=6}[$Geometry]
$Root = Split-Path -Parent $PSScriptRoot
$OdinRoot = if ($env:ODIN_ROOT) { $env:ODIN_ROOT } else { [Environment]::GetEnvironmentVariable('ODIN_ROOT','User') }
$Odin = Join-Path $OdinRoot 'odin.exe'
$Stage = Join-Path $Root 'bin\wallrun-tests'
New-Item -ItemType Directory -Force -Path $Stage | Out-Null
Get-ChildItem -LiteralPath $Stage -Filter '*.odin' -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
Copy-Item (Join-Path $Root 'src\*.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'wallrun_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'slide_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'movement_replay_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'vertical_movement_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'wall_entry_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'remote_movement_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'movement_camera_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'movement_stress_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'wall_bend_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'wall_identity_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'ore_wallrun_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'ore_transition_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'ore_input_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'ore_chain_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'movement_correction_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'camera_corner_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'camera_ore_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'camera_floor_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'movement_cycle_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'air_jump_tests.odin') $Stage -Force
if ($AirJumpOnly) {
    & $Odin run $Stage "-out:$Root\bin\air-jump-tests.exe" -define:AIR_JUMP_TESTS=true -o:minimal
} else {
    & $Odin run $Stage "-out:$Root\bin\wallrun-tests.exe" -define:AIR_JUMP_COUNT=0 -o:minimal
}
if ($LASTEXITCODE -ne 0) { throw 'Wall-run behavioral tests failed' }
if (-not $AirJumpOnly) {
    & $Odin run $Stage "-out:$Root\bin\air-jump-tests.exe" -define:AIR_JUMP_TESTS=true -o:minimal
    if ($LASTEXITCODE -ne 0) { throw 'Air-jump behavioral tests failed' }
}
if ($OreFast -and -not $AirJumpOnly) {
    & $Odin run $Stage "-out:$Root\bin\wallrun-fast-tests.exe" -define:AIR_JUMP_COUNT=0 -define:WALLRUN_COURSE=true -define:WALLRUN_GEOMETRY_DEMO=6 -define:WALLRUN_ORE_FAST_DEMO=true "-define:WALLRUN_ORE_SEAM_DEMO=$($OreSeam.IsPresent.ToString().ToLower())" "-define:WALLRUN_ORE_REVERSE_DEMO=$($OreReverse.IsPresent.ToString().ToLower())" -o:minimal
    if ($LASTEXITCODE -ne 0) { throw 'Fast ore course behavioral test failed' }
}
if (-not $AirJumpOnly) { & (Join-Path $PSScriptRoot 'run_server_movement_inputs.ps1') }
if ($BuildGame) {
    $env:ODIN_ROOT = $OdinRoot
    if (-not $env:GLSLANG) { $env:GLSLANG = [Environment]::GetEnvironmentVariable('GLSLANG','User') }
    foreach ($Target in @('server','client_vk')) {
        $Dest = Join-Path $Root "bin\wallrun-$Target-src"
        New-Item -ItemType Directory -Force -Path $Dest | Out-Null
        Get-ChildItem -LiteralPath $Dest -Filter '*.odin' -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
        Copy-Item (Join-Path $Root 'src\*.odin') $Dest -Force
        if ($Target -eq 'server') { Copy-Item (Join-Path $Root 'src\server\*.odin') $Dest -Force }
        else {
            Copy-Item (Join-Path $Root 'src\client\*.odin') $Dest -Force
            Copy-Item (Join-Path $Root 'src\client\vk\*.odin') $Dest -Force
            & (Join-Path $Root 'shaders\vk\compile.ps1') -OutDir (Join-Path $Dest 'spv')
        }
        $AutoFlags = @()
        $AutoFlags += "-define:AIR_JUMP_COUNT=$AirJumps"
        $AutoFlags += "-define:WALLRUN_TUNNEL_DEMO=$($Tunnel.IsPresent.ToString().ToLower())"
        $AutoFlags += "-define:WALLRUN_SLIDE_CYCLE_COURSE=$($SlideCycle.IsPresent.ToString().ToLower())"
        $AutoFlags += "-define:WALLRUN_GEOMETRY_DEMO=$GeometryId"
        $AutoFlags += "-define:WALLRUN_ORE_BREAK_DEMO=$($OreBreak.IsPresent.ToString().ToLower())"
        $AutoFlags += "-define:WALLRUN_ORE_FAST_DEMO=$($OreFast.IsPresent.ToString().ToLower())"
        $AutoFlags += "-define:WALLRUN_ORE_SEAM_DEMO=$($OreSeam.IsPresent.ToString().ToLower())"
        $AutoFlags += "-define:WALLRUN_ORE_REVERSE_DEMO=$($OreReverse.IsPresent.ToString().ToLower())"
        $AutoFlags += "-define:WALLRUN_ORE_CHAIN_DEMO=$($OreChain.IsPresent.ToString().ToLower())"
        if ($Target -eq 'client_vk') {
            $AutoFlags += "-define:WALLRUN_AUTOPLAY=$($Autoplay.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_CYCLE_BUFFER=$($CycleBuffer.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_ORE_INPUT_DEMO=$($OreInput.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_ORE_CHAIN_BUFFER=$($OreChainBuffer.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_ORE_JUMP_TIMING=$OreJumpTimingId"
            $AutoFlags += "-define:WALLRUN_REMOTE_GAPS=$($RemoteGaps.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_STALE_OWNER=$($StaleOwner.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_OWNER_CORRECTION=$($OwnerCorrection.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_OCCLUDED_CORRECTION=$($OccludedCorrection.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_CAMERA_CLEARANCE=$($CameraClearance.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_BEND_INPUT_DEMO=$($BendInput.IsPresent.ToString().ToLower())"
            $AutoFlags += "-define:WALLRUN_BEND_JUMP_DEMO=$($BendJump.IsPresent.ToString().ToLower())"
        }
        & $Odin build $Dest "-out:$Root\bin\wallrun-$Target.exe" "-collection:game=$Root" -define:WALLRUN_COURSE=true -define:WALLRUN_DEBUG=true @AutoFlags -o:speed
        if ($LASTEXITCODE -ne 0) { throw "$Target course build failed" }
    }
    $SdlSource = Join-Path $OdinRoot 'vendor\sdl3\SDL3.dll'
    $SdlDest = Join-Path $Root 'bin\SDL3.dll'
    if (-not (Test-Path -LiteralPath $SdlDest) -or (Get-FileHash $SdlSource).Hash -ne (Get-FileHash $SdlDest).Hash) {
        Copy-Item -LiteralPath $SdlSource -Destination $SdlDest -Force
    }
}
