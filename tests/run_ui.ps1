# Interface layout and hit feedback tests (tests/ui_tests.odin). No window or GPU.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$OdinRoot = if ($env:ODIN_ROOT) { $env:ODIN_ROOT } else { [Environment]::GetEnvironmentVariable('ODIN_ROOT','User') }
$Odin = Join-Path $OdinRoot 'odin.exe'
$Stage = Join-Path $Root 'bin\ui-tests'
New-Item -ItemType Directory -Force -Path $Stage | Out-Null
Get-ChildItem -LiteralPath $Stage -Filter '*.odin' -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
Copy-Item (Join-Path $Root 'src\*.odin') $Stage -Force
Copy-Item (Join-Path $Root 'src\client\*.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'ui_tests.odin') $Stage -Force
Copy-Item (Join-Path $PSScriptRoot 'ui_states.odin') $Stage -Force
# One thread: the tests share the client's globals.
& $Odin test $Stage "-out:$Root\bin\ui-tests.exe" "-collection:game=$Root" -define:UI_AUDIT=true -define:ODIN_TEST_THREADS=1 -o:speed
if ($LASTEXITCODE -ne 0) { throw 'Interface tests failed' }
