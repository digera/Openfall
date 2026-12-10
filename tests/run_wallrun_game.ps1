# First build with: ./tests/run_wallrun.ps1 -BuildGame -Autoplay
# Starts an isolated server, runs the real graphical client and checks its
# scripted movement report. Always stops only the processes it started.
param([switch]$PacketLoss,[ValidateRange(1,2)][int]$Clients=1)
$ErrorActionPreference='Stop'
$Root=Split-Path -Parent $PSScriptRoot
$savedPort=$env:NEXUS_PORT; $savedIP=$env:SERVER_IP; $savedBots=$env:BOTS_PER_TEAM
$savedLoss=$env:NEXUS_SIM_LOSS
$server=$null; $ownedClients=@()
try {
    $env:NEXUS_PORT='27125'; $env:SERVER_IP='127.0.0.1'; $env:BOTS_PER_TEAM='0'
    if ($PacketLoss) { $env:NEXUS_SIM_LOSS='1' } else { $env:NEXUS_SIM_LOSS=$null }
    if (Get-NetUDPEndpoint -LocalPort 27125 -ErrorAction SilentlyContinue) { throw 'Test port 27125 already in use' }
    $server=Start-Process "$Root\bin\wallrun-server.exe" -WorkingDirectory $Root -WindowStyle Hidden -RedirectStandardOutput "$Root\bin\wallrun-server.log" -RedirectStandardError "$Root\bin\wallrun-server.err" -PassThru
    for ($index=1; $index -le $Clients; $index++) {
        $suffix=if ($index -eq 1) { '' } else { "-$index" }
        $logPath="$Root\bin\wallrun-client$suffix.log"; $errorPath="$Root\bin\wallrun-client$suffix.err"
        $process=Start-Process "$Root\bin\wallrun-client_vk.exe" -WorkingDirectory $Root -RedirectStandardOutput $logPath -RedirectStandardError $errorPath -PassThru
        $ownedClients+=@{Process=$process;Log=$logPath;Error=$errorPath}
    }
    foreach ($owned in $ownedClients) {
        $client=$owned.Process
        if (-not $client.WaitForExit(25000)) { throw 'Graphical smoke test timed out' }
        $client.Refresh()
        $log=Get-Content $owned.Log -Raw
        Write-Output $log
        if ($client.ExitCode -ne 0 -or $log -notmatch '(\[(Wallrun|Tunnel|Geometry) demo\] ticks=600 |\[Cycle demo\] ticks=1200 )') {
            Get-Content $owned.Error
            throw "Graphical smoke test failed ($($client.ExitCode))"
        }
        if ((Get-Item $owned.Error).Length -gt 0) { throw 'Graphical client wrote stderr' }
        if ($Clients -gt 1 -and $log -notmatch '\[Movement peers\] seen=true crouched=true sliding=true pose_smoothed=true unsafe_pose=0\b') { throw 'Peer movement/stance was missing or penetrated geometry' }
    }
    if ($server.HasExited -or (Get-Item "$Root\bin\wallrun-server.err").Length -gt 0) { throw 'Smoke server failed; inspect bin/wallrun-server.err' }
    Write-Output "PASS graphical Vulkan wall-run smoke test ($Clients client(s))"
} finally {
    foreach ($owned in $ownedClients) { if (-not $owned.Process.HasExited) { Stop-Process -Id $owned.Process.Id -Force } }
    if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force }
    $env:NEXUS_PORT=$savedPort; $env:SERVER_IP=$savedIP; $env:BOTS_PER_TEAM=$savedBots
    $env:NEXUS_SIM_LOSS=$savedLoss
}
