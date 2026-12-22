# Rock physics, vacuum, crusher and rock packet tests (tests/rock_tests.odin).
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$OdinRoot = if ($env:ODIN_ROOT) { $env:ODIN_ROOT } else { [Environment]::GetEnvironmentVariable('ODIN_ROOT','User') }
$Odin = Join-Path $OdinRoot 'odin.exe'
$Stage = Join-Path $Root 'bin\rock-tests'
New-Item -ItemType Directory -Force -Path $Stage | Out-Null
Get-ChildItem -LiteralPath $Stage -Filter '*.odin' -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
Copy-Item (Join-Path $Root 'src\*.odin') $Stage -Force
Copy-Item (Join-Path $Root 'src\server\*.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'rock_tests.odin') $Stage -Force
# Its own main, not the server's.
Get-ChildItem -LiteralPath $Stage -Filter 'main_server*.odin' -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
& $Odin run $Stage "-out:$Root\bin\rock-tests.exe" -o:speed
if ($LASTEXITCODE -ne 0) { throw 'Rock tests failed' }
