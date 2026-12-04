# GPU handover guard: keeps Windows games in full control of the GPU.
#
# While a game or launcher is running, inference is stopped so the GPU returns
# to Windows entirely. After the GPU has been game-free for a few minutes it
# comes back automatically.
#
# Design note: inference runs natively on Windows as the scheduled task
# "LlamaServe" (llama.cpp's llama-server.exe, not Ollama), so pause/resume is a
# plain task stop/start -- no WSL, no Docker, no container recreation.
#
# The guard keys on game/launcher processes plus an explicit manual switch. It
# deliberately does NOT pause on VRAM or utilisation readings: inference's own
# ~10 GB would be misread as foreign use and the guard would stop inference in a
# loop.
#
# Run at boot as SYSTEM (installed by gpu-guard-install.ps1).
# Manual control:
#   powershell -File gpu-guard.ps1 -Status
#   powershell -File gpu-guard.ps1 -Pause      # give the GPU to Windows now
#   powershell -File gpu-guard.ps1 -Resume     # bring inference back now
# A manual pause is cleared automatically when a game was never involved, so a
# forgotten pause cannot disable inference forever.

param(
    [switch]$Status,
    [switch]$Pause,
    [switch]$Resume,
    [int]$QuietSeconds = 300,          # game-free time before inference returns
    [int]$PollSeconds  = 30,
    [int]$MaxPausedSeconds = 6 * 3600  # watchdog: never stay paused longer than this
)

$ErrorActionPreference = 'SilentlyContinue'
$inferHost  = 'http://192.168.8.177:20128'  # llama-server, bound 0.0.0.0
$serveTask  = 'LlamaServe'
$guardDir  = Join-Path $env:ProgramData 'gpu-guard'
$logFile   = Join-Path $guardDir 'gpu-guard.log'
$stateFile = Join-Path $guardDir 'paused'
$manualFile = Join-Path $guardDir 'manual-pause'
New-Item -ItemType Directory -Force -Path $guardDir | Out-Null

# Launchers and games only. Never driver daemons (nvcontainer, NVDisplay.Container)
# or chat apps (Discord), which run all day and would pause inference forever.
$gamePatterns = @(
    'steam', 'steamwebhelper', 'epicgameslauncher', 'battle.net', 'riotclient',
    'valorant', 'cs2', 'dota2', 'GTA', 'RDR2', 'Cyberpunk', 'witcher3',
    'eldenring', 'ForzaHorizon', 'FlightSimulator', 'obs64', 'vlc'
)

function Write-Log($msg) {
    "$(Get-Date -Format o) $msg" | Out-File -FilePath $logFile -Append -Encoding utf8
}

function Find-GameProcess {
    foreach ($p in (Get-Process)) {
        $n = $p.ProcessName
        foreach ($g in $gamePatterns) {
            if ($n -like "*$g*") { return $n }
        }
    }
    return $null
}

function Get-GpuInfo {
    $out = & nvidia-smi --query-gpu=memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits
    if (-not $out) { return $null }
    $f = $out -split ','
    return [pscustomobject]@{ UsedMb = [double]$f[0].Trim(); TotalMb = [double]$f[1].Trim(); Util = [double]$f[2].Trim() }
}

function Test-Inference {
    # /health returns 200 once the model is loaded and ready to answer.
    try {
        $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "$inferHost/health"
        return ($r.StatusCode -eq 200)
    } catch { return $false }
}

function Stop-Inference($reason) {
    # Stop the task, then make sure no orphaned server holds VRAM.
    Stop-ScheduledTask -TaskName $serveTask -ErrorAction SilentlyContinue
    Get-Process llama-server -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    # The serve wrapper loops, so kill any cmd running it as well.
    Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*llama-serve*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Set-Content -Path $stateFile -Value (Get-Date -Format o)
    Write-Log "inference paused ($reason) - GPU released to Windows"
}

function Start-Inference {
    if (-not (Test-Inference)) {
        Start-ScheduledTask -TaskName $serveTask -ErrorAction SilentlyContinue
        for ($i = 0; $i -lt 20; $i++) {
            Start-Sleep -Seconds 2
            if (Test-Inference) { break }
        }
    }
    Remove-Item -Path $stateFile -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $manualFile -Force -ErrorAction SilentlyContinue
    $script:quietSince = Get-Date
    Write-Log 'inference resumed'
}

$script:quietSince = $null

if ($Status) {
    $gpu = Get-GpuInfo
    $api = 'unreachable'
    try { $api = 'health ' + (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "$inferHost/health").StatusCode } catch { $api = 'unreachable' }
    [pscustomobject]@{
        Paused       = (Test-Path $stateFile)
        ManualPause  = (Test-Path $manualFile)
        GameProcess  = (Find-GameProcess)
        GpuUsedMb    = $gpu.UsedMb
        GpuUtilPct   = $gpu.Util
        ServiceTask  = (Get-ScheduledTask -TaskName $serveTask -ErrorAction SilentlyContinue).State
        Endpoint     = $api
    } | Format-List
    exit 0
}

if ($Pause)  { Set-Content -Path $manualFile -Value (Get-Date -Format o); Stop-Inference 'manual'; exit 0 }
if ($Resume) { Start-Inference; exit 0 }

Write-Log 'guard started'

# LlamaServe is an AtStartup task, so the server normally comes back by
# itself. Start-Inference only acts when the endpoint is actually dead, which
# also covers a task that failed to start.
if (-not (Find-GameProcess)) {
    if (-not (Test-Inference)) {
        Write-Log 'startup: inference not serving, starting it'
        Start-Inference
    }
}

while ($true) {
    $game = Find-GameProcess
    $manual = Test-Path $manualFile
    $paused = Test-Path $stateFile

    if ($game -or $manual) {
        $script:quietSince = $null
        if (-not $paused) {
            Stop-Inference $(if ($game) { "game=$game" } else { 'manual' })
        }
        # A manual pause unrelated to any game expires on its own.
        if ($manual -and -not $game) {
            $since = (Get-Item $manualFile).CreationTime
            if (((Get-Date) - $since).TotalSeconds -ge $MaxPausedSeconds) {
                Write-Log 'watchdog: manual pause expired, resuming'
                Start-Inference
            }
        }
    }
    else {
        if ($null -eq $script:quietSince) { $script:quietSince = Get-Date }
        $quietFor = ((Get-Date) - $script:quietSince).TotalSeconds
        if ($paused -and $quietFor -ge $QuietSeconds) { Start-Inference }
    }

    # Watchdog: a stale pause must never leave Hindsight without a model.
    if ((Test-Path $stateFile) -and -not $game) {
        $since = (Get-Item $stateFile).CreationTime
        if (((Get-Date) - $since).TotalSeconds -ge $MaxPausedSeconds) {
            Write-Log "watchdog: paused beyond $MaxPausedSeconds s, resuming"
            Start-Inference
        }
    }
    Start-Sleep -Seconds $PollSeconds
}
