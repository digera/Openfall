# Screen tile bounds against the scene shader's reaches (tests/tile_tests.odin).
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$OdinRoot = if ($env:ODIN_ROOT) { $env:ODIN_ROOT } else { [Environment]::GetEnvironmentVariable('ODIN_ROOT','User') }
$Odin = Join-Path $OdinRoot 'odin.exe'
$Stage = Join-Path $Root 'bin\tile-tests'
New-Item -ItemType Directory -Force -Path $Stage | Out-Null
Get-ChildItem -LiteralPath $Stage -Filter '*.odin' -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
Copy-Item (Join-Path $Root 'src\*.odin') $Stage -Force
Copy-Item (Join-Path $Root 'src\client\*.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'tile_tests.odin') $Stage -Force
Copy-Item (Join-Path $Root 'shaders\scene.glsl') $Stage -Force
& $Odin run $Stage "-out:$Root\bin\tile-tests.exe" "-collection:game=$Root" -o:speed
if ($LASTEXITCODE -ne 0) { throw 'Tile tests failed' }
