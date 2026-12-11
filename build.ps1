param(
    [ValidateSet("server", "client", "client_vk", "testclient", "both")]
    [string]$Target = "both",
    [switch]$Run,
    [switch]$Release,
    [switch]$StageOnly
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$odinRoot = if ($env:ODIN_ROOT) { $env:ODIN_ROOT } else { [Environment]::GetEnvironmentVariable("ODIN_ROOT", "User") }
$Odin = if ($odinRoot) { Join-Path $odinRoot "odin.exe" } else { (Get-Command odin.exe -ErrorAction SilentlyContinue).Source }
$OutDir = Join-Path $Root "bin"
$SrcDir = Join-Path $Root "src"

if (-not $StageOnly -and (-not $Odin -or -not (Test-Path $Odin))) {
    Write-Error "Odin not found. Set ODIN_ROOT to its installation directory or put odin.exe on PATH."
}
# client_vk is the old name of the client target, kept so existing commands work.
if ($Target -eq "client_vk") { $Target = "client" }
if ($StageOnly -and $Target -ne "server") {
    Write-Error "-StageOnly is only valid with -Target server"
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$modeArgs = @()
if ($Release) {
    $modeArgs += "-o:speed"
} else {
    $modeArgs += "-debug"
}

# Each target is the shared game code in src\*.odin plus its own folders.
# Keep in sync with .github/scripts/release-build.sh.
function Copy-StagedSources {
    param(
        [string]$Dest,
        [string[]]$Dirs
    )

    if (Test-Path $Dest) {
        Remove-Item -Recurse -Force $Dest
    }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null

    foreach ($dir in @($SrcDir) + @($Dirs | ForEach-Object { Join-Path $SrcDir $_ })) {
        Get-ChildItem -Path $dir -Filter "*.odin" -File | ForEach-Object {
            Copy-Item $_.FullName (Join-Path $Dest $_.Name)
        }
    }
}

function Build-OdinPackage {
    param(
        [string]$PackageDir,
        [string]$OutFile,
        [string[]]$ExtraArgs
    )

    $odinArgs = @(
        "build", $PackageDir,
        "-out:$OutFile"
    ) + $ExtraArgs + $modeArgs

    & $Odin @odinArgs
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
    if (-not (Test-Path $OutFile)) {
        Write-Error "Odin reported success but did not write $OutFile"
    }
}

if ($Target -eq "server" -or $Target -eq "both") {
    Write-Host ">> Staging headless server sources..."
    $tmp = Join-Path $OutDir "server_src"
    Copy-StagedSources -Dest $tmp -Dirs @("server")
    if ($StageOnly) {
        Write-Host ">> Staged $tmp"
        return
    }
    Write-Host ">> Building headless server..."
    $serverOut = Join-Path $OutDir "nexus_server.exe"
    Build-OdinPackage -PackageDir $tmp -OutFile $serverOut -ExtraArgs @()
    Remove-Item -Recurse -Force $tmp
    Write-Host ">> Built $serverOut"
}

if ($Target -eq "client" -or $Target -eq "both") {
    # SDL3 window + Vulkan renderer. Needs glslangValidator (Vulkan SDK) and
    # ships SDL3.dll from Odin's vendor folder beside the exe.
    Write-Host ">> Building Vulkan client..."
    $tmp = Join-Path $OutDir "vk_client_src"
    Copy-StagedSources -Dest $tmp -Dirs @("client", "client/vk")
    & (Join-Path $Root "shaders/vk/compile.ps1") -OutDir (Join-Path $tmp "spv")
    Build-OdinPackage -PackageDir $tmp -OutFile (Join-Path $OutDir "nexus_client.exe") -ExtraArgs @("-collection:game=$Root")
    Remove-Item -Recurse -Force $tmp
    $sdlDll = Join-Path (Split-Path -Parent $Odin) "vendor/sdl3/SDL3.dll"
    if (Test-Path $sdlDll) {
        $sdlDest = Join-Path $OutDir "SDL3.dll"
        if (-not (Test-Path $sdlDest) -or (Get-FileHash $sdlDll).Hash -ne (Get-FileHash $sdlDest).Hash) {
            Copy-Item -LiteralPath $sdlDll -Destination $sdlDest -Force
        }
    } else {
        Write-Warning "SDL3.dll not found at $sdlDll; copy it beside nexus_client.exe"
    }
    Write-Host ">> Built $(Join-Path $OutDir 'nexus_client.exe')"
}

if ($Target -eq "testclient") {
    Write-Host ">> Building headless test client..."
    $tmp = Join-Path $OutDir "client_src"
    Copy-StagedSources -Dest $tmp -Dirs @("test_client")
    Build-OdinPackage -PackageDir $tmp -OutFile (Join-Path $OutDir "nexus_client_test.exe")
    Remove-Item -Recurse -Force $tmp
    Write-Host ">> Built $(Join-Path $OutDir 'nexus_client_test.exe')"
}

Write-Host ""
Write-Host "Playtest:"
Write-Host "  .\bin\nexus_client.exe              # defaults to primord.io:27015"
Write-Host "  `$env:SERVER_IP = '127.0.0.1'       # local dedicated server"
Write-Host "  .\bin\nexus_server.exe"

if ($Run) {
    if ($Target -eq "client") {
        & (Join-Path $OutDir "nexus_client.exe")
    } elseif ($Target -eq "testclient") {
        & (Join-Path $OutDir "nexus_client_test.exe")
    } else {
        & (Join-Path $OutDir "nexus_server.exe")
    }
}
