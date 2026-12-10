# First build with: ./tests/run_wallrun.ps1 -BuildGame -Autoplay
# Starts an isolated server, runs the real graphical client and checks its
# scripted movement report. Always stops only the processes it started.
param([switch]$PacketLoss)
$ErrorActionPreference='Stop'
$Root=Split-Path -Parent $PSScriptRoot
$savedPort=$env:NEXUS_PORT; $savedIP=$env:SERVER_IP; $savedBots=$env:BOTS_PER_TEAM
$savedLoss=$env:NEXUS_SIM_LOSS
$server=$null; $client=$null
try {
    $env:NEXUS_PORT='27125'; $env:SERVER_IP='127.0.0.1'; $env:BOTS_PER_TEAM='0'
    if ($PacketLoss) { $env:NEXUS_SIM_LOSS='1' } else { $env:NEXUS_SIM_LOSS=$null }
    if (Get-NetUDPEndpoint -LocalPort 27125 -ErrorAction SilentlyContinue) { throw 'Test port 27125 already in use' }
    $server=Start-Process "$Root\bin\wallrun-server.exe" -WorkingDirectory $Root -WindowStyle Hidden -RedirectStandardOutput "$Root\bin\wallrun-server.log" -RedirectStandardError "$Root\bin\wallrun-server.err" -PassThru
    $client=Start-Process "$Root\bin\wallrun-client_vk.exe" -WorkingDirectory $Root -RedirectStandardOutput "$Root\bin\wallrun-client.log" -RedirectStandardError "$Root\bin\wallrun-client.err" -PassThru
    if (-not $client.WaitForExit(25000)) { throw 'Graphical smoke test timed out' }
    $client.Refresh()
    $log=Get-Content "$Root\bin\wallrun-client.log" -Raw
    Write-Output $log
    if ($client.ExitCode -ne 0 -or $log -notmatch '\[(Wallrun|Tunnel|Geometry) demo\] ticks=600 ') {
        Get-Content "$Root\bin\wallrun-client.err"
        throw "Graphical smoke test failed ($($client.ExitCode))"
    }
    if ((Get-Item "$Root\bin\wallrun-client.err").Length -gt 0) { throw 'Graphical client wrote stderr' }
    if ($server.HasExited -or (Get-Item "$Root\bin\wallrun-server.err").Length -gt 0) { throw 'Smoke server failed; inspect bin/wallrun-server.err' }
    Write-Output 'PASS graphical Vulkan wall-run smoke test'
} finally {
    foreach ($p in @($client,$server)) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force } }
    $env:NEXUS_PORT=$savedPort; $env:SERVER_IP=$savedIP; $env:BOTS_PER_TEAM=$savedBots
    $env:NEXUS_SIM_LOSS=$savedLoss
}
