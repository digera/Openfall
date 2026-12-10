# Exercise the real server input queue and movement with redundant lossy input.
$ErrorActionPreference='Stop'
$Root=Split-Path -Parent $PSScriptRoot
$odinRoot=if ($env:ODIN_ROOT) { $env:ODIN_ROOT } else { [Environment]::GetEnvironmentVariable('ODIN_ROOT','User') }
$odin=Join-Path $odinRoot 'odin.exe'
$stage=Join-Path $Root 'bin\server-movement-input-tests'
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Get-ChildItem -LiteralPath $stage -Filter '*.odin' -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
Copy-Item (Join-Path $Root 'src\*.odin') $stage -Force
Get-ChildItem (Join-Path $Root 'src\server') -Filter '*.odin' -File | Where-Object Name -ne 'main_server.odin' | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $stage -Force }
Copy-Item (Join-Path $PSScriptRoot 'server_movement_input_tests.odin') $stage -Force
& $odin run $stage "-out:$Root\bin\server-movement-input-tests.exe" -define:AIR_JUMP_COUNT=0 -define:WALLRUN_COURSE=true -define:WALLRUN_GEOMETRY_DEMO=6 -define:WALLRUN_ORE_FAST_DEMO=true -o:minimal
if ($LASTEXITCODE -ne 0) { throw 'Server movement input tests failed' }
