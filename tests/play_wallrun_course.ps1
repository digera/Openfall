# Builds a playable (not autoplay) course. Closing the game stops its server.
param([ValidateRange(1024,65535)][int]$Port=27126)
$ErrorActionPreference='Stop'
$Root=Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'run_wallrun.ps1') -BuildGame
$savedPort=$env:NEXUS_PORT; $savedIP=$env:SERVER_IP; $savedBots=$env:BOTS_PER_TEAM
$savedLoss=$env:NEXUS_SIM_LOSS
$server=$null; $client=$null
try {
    if (Get-NetUDPEndpoint -LocalPort $Port -ErrorAction SilentlyContinue) { throw "UDP $Port is already in use; choose -Port" }
    $env:NEXUS_PORT="$Port"; $env:SERVER_IP='127.0.0.1'; $env:BOTS_PER_TEAM='0'; $env:NEXUS_SIM_LOSS=$null
    $server=Start-Process "$Root\bin\wallrun-server.exe" -WorkingDirectory $Root -WindowStyle Hidden -RedirectStandardOutput "$Root\bin\course-server.log" -RedirectStandardError "$Root\bin\course-server.err" -PassThru
    $client=Start-Process "$Root\bin\wallrun-client_vk.exe" -WorkingDirectory $Root -RedirectStandardOutput "$Root\bin\course-client.log" -RedirectStandardError "$Root\bin\course-client.err" -PassThru
    Write-Host 'Choose a team, click to capture the mouse, then sprint and jump toward either wall.'
    Write-Host 'Space jumps outward from a wall; release and press again for the next jump. Close the game to stop the course server.'
    $client.WaitForExit()
    if ($client.ExitCode -ne 0) { throw "Course client exited with $($client.ExitCode); see bin/course-client.err" }
} finally {
    foreach ($p in @($client,$server)) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force } }
    $env:NEXUS_PORT=$savedPort; $env:SERVER_IP=$savedIP; $env:BOTS_PER_TEAM=$savedBots; $env:NEXUS_SIM_LOSS=$savedLoss
}
