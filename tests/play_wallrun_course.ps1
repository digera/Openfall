# Builds a playable (not autoplay) course. Closing the game stops its server.
param([ValidateRange(1024,65535)][int]$Port=27126,
    [ValidateSet('Corridor','Tunnel','SlideCycle','Angle','Short','Corner','Bend','Segments','Ore','OreSeam','OreReverse','OreChain')][string]$Section='Corridor')
$ErrorActionPreference='Stop'
$Root=Split-Path -Parent $PSScriptRoot
$geometry=if (@('Angle','Short','Corner','Bend','Segments','Ore') -contains $Section) { $Section } else { 'None' }
if ($Section -in @('OreSeam','OreReverse','OreChain')) { $geometry='Ore' }
& (Join-Path $PSScriptRoot 'run_wallrun.ps1') -BuildGame -Tunnel:($Section -eq 'Tunnel') -SlideCycle:($Section -eq 'SlideCycle') -Geometry $geometry -OreSeam:($Section -in @('OreSeam','OreReverse')) -OreReverse:($Section -eq 'OreReverse') -OreChain:($Section -eq 'OreChain')
$savedPort=$env:NEXUS_PORT; $savedIP=$env:SERVER_IP; $savedBots=$env:BOTS_PER_TEAM
$savedLoss=$env:NEXUS_SIM_LOSS
$server=$null; $client=$null
try {
    if (Get-NetUDPEndpoint -LocalPort $Port -ErrorAction SilentlyContinue) { throw "UDP $Port is already in use; choose -Port" }
    $env:NEXUS_PORT="$Port"; $env:SERVER_IP='127.0.0.1'; $env:BOTS_PER_TEAM='0'; $env:NEXUS_SIM_LOSS=$null
    $server=Start-Process "$Root\bin\wallrun-server.exe" -WorkingDirectory $Root -WindowStyle Hidden -RedirectStandardOutput "$Root\bin\course-server.log" -RedirectStandardError "$Root\bin\course-server.err" -PassThru
    $client=Start-Process "$Root\bin\wallrun-client_vk.exe" -WorkingDirectory $Root -RedirectStandardOutput "$Root\bin\course-client.log" -RedirectStandardError "$Root\bin\course-client.err" -PassThru
    Write-Host "Course section: $Section. Choose a team, click to capture the mouse, then sprint and jump."
    Write-Host 'Space jumps outward from a wall; release and press again for an extra air jump. Landing or a new wall run refreshes it. Close the game to stop the course server.'
    if ($Section -eq 'SlideCycle') { Write-Host 'Jump off the wall, hold crouch for the landing slide, steer back toward the wall and jump again. After spending the air jump, press jump shortly before landing to practice buffered hops.' }
    while (-not $client.WaitForExit(1000)) {
        if ($server.HasExited) { throw 'Course server exited unexpectedly; see bin/course-server.err' }
    }
    $client.Refresh()
    if ($client.ExitCode -ne 0) { throw "Course client exited with $($client.ExitCode); see bin/course-client.err" }
    if ((Get-Item "$Root\bin\course-client.err").Length -gt 0 -or (Get-Item "$Root\bin\course-server.err").Length -gt 0) { throw 'Course wrote stderr; inspect bin/course-*.err' }
} finally {
    foreach ($p in @($client,$server)) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force } }
    $env:NEXUS_PORT=$savedPort; $env:SERVER_IP=$savedIP; $env:BOTS_PER_TEAM=$savedBots; $env:NEXUS_SIM_LOSS=$savedLoss
}
