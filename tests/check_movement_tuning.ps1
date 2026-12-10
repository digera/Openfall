# Verify default behavior, then ensure invalid tuning is rejected at compile time.
# Only the ignored test staging copy is modified, and it is always restored.
$ErrorActionPreference='Stop'
$Root=Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'run_wallrun.ps1')
$odinRoot=if ($env:ODIN_ROOT) { $env:ODIN_ROOT } else { [Environment]::GetEnvironmentVariable('ODIN_ROOT','User') }
$odin=Join-Path $odinRoot 'odin.exe'
$stage=Join-Path $Root 'bin\wallrun-tests'
$configPath=Join-Path $stage 'movement_config.odin'
$original=[IO.File]::ReadAllText($configPath)
$cases=@(
    @{Name='head-on';Block='WALLRUN';Field='min_tangent';Value='0'},
    @{Name='entry-loss';Block='WALLRUN';Field='entry_boost';Value='-0.1'},
    @{Name='jump-loss';Block='WALLRUN';Field='jump_boost';Value='-0.1'},
    @{Name='zero-probe';Block='WALLRUN';Field='probe';Value='0'},
    @{Name='floor-entry';Block='WALLRUN';Field='max_normal_z';Value='1'},
    @{Name='lock-disabled';Block='WALLRUN';Field='normal_match';Value='1'},
    @{Name='invalid-corner-match';Block='WALLRUN';Field='corner_normal_match';Value='0'},
    @{Name='negative-surface-gap';Block='WALLRUN';Field='surface_join_tolerance';Value='-0.1'},
    @{Name='excessive-curve-lead';Block='WALLRUN';Field='curve_lead';Value='1.1'},
    @{Name='zero-curve-step';Block='WALLRUN';Field='curve_step';Value='0'},
    @{Name='excessive-curve-step';Block='WALLRUN';Field='curve_step';Value='0.31'},
    @{Name='tilt-diverge';Block='WALLRUN';Field='tilt_rate';Value='-1'},
    @{Name='strafe-tilt-diverge';Block='MOVEMENT_CAMERA';Field='strafe_roll_rate';Value='-1'},
    @{Name='strafe-tilt-reversed';Block='MOVEMENT_CAMERA';Field='strafe_roll_per_speed';Value='-0.1'},
    @{Name='zero-correction-limit';Block='MOVEMENT_CAMERA';Field='correction_limit';Value='0'},
    @{Name='correction-diverge';Block='MOVEMENT_CAMERA';Field='correction_rate';Value='-1'},
    @{Name='slide-loss';Block='SLIDE';Field='entry_boost';Value='-0.1'},
    @{Name='slide-accelerate';Block='SLIDE';Field='drag';Value='-1'},
    @{Name='slide-reversed-range';Block='SLIDE';Field='min_speed';Value='0'}
)
try {
    foreach ($case in $cases) {
        $block=[regex]::Match($original,[regex]::Escape($case.Block)+' :: struct \{[\s\S]*?\}\{(?<values>[^}]+)\}')
        if (-not $block.Success) { throw "Missing tuning block $($case.Block)" }
        $values=$block.Groups['values']
        $assignment=[regex]::new('(?<prefix>\b'+[regex]::Escape($case.Field)+'\s*=\s*)[^,\r\n]+')
        if ($assignment.Matches($values.Value).Count -ne 1) { throw "Expected one assignment for $($case.Block).$($case.Field)" }
        $changed=$assignment.Replace($values.Value,[System.Text.RegularExpressions.MatchEvaluator]{param($match) $match.Groups['prefix'].Value+$case.Value})
        $variant=$original.Substring(0,$values.Index)+$changed+$original.Substring($values.Index+$values.Length)
        [IO.File]::WriteAllText($configPath,$variant)
        $log=Join-Path $Root "bin\invalid-tuning-$($case.Name).log"
        & $odin check $stage *> $log
        if ($LASTEXITCODE -eq 0) { throw "Invalid tuning compiled: $($case.Name)" }
        if ((Get-Content $log -Raw) -notmatch 'Error: Compile time assertion:') { throw "Unexpected compiler failure; inspect $log" }
        Write-Output "PASS rejected invalid tuning: $($case.Name)"
    }
} finally {
    [IO.File]::WriteAllText($configPath,$original)
}
Write-Output "TUNING: $($cases.Count) invalid configurations rejected; staging restored"
exit 0
