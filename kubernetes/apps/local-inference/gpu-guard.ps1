# GPU handover guard: keeps Windows games in full control of the GPU.
#
# While a game or launcher is running, inference is stopped and its container
# removed so the GPU returns to Windows entirely. After the GPU has been
# game-free for a few minutes, Ollama comes back automatically.
#
# Design note: this machine runs inference inside WSL, and Windows' nvidia-smi
# cannot attribute WSL VRAM to a process, while this driver exposes no per-
# process GPU counters. So the guard keys on game/launcher processes plus an
# explicit manual switch. It deliberately does NOT pause on VRAM or utilisation
# readings: inference's own ~10 GB would be misread as foreign use and the guard
# would stop inference in a loop.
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
$wslDistro = 'Ubuntu'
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

function Invoke-Wsl($cmd) {
    & wsl.exe -d $wslDistro -u root -- bash -lc $cmd 2>&1 | Out-Null
}

function Stop-Inference($reason) {
    Invoke-Wsl 'docker stop ollama >/dev/null 2>&1; docker rm -f ollama >/dev/null 2>&1; pkill -f "ollama serve" >/dev/null 2>&1; true'
    Set-Content -Path $stateFile -Value (Get-Date -Format o)
    Write-Log "inference paused ($reason) - GPU released to Windows"
}

function Start-Inference {
    # Recreate rather than `docker start`: a restarted container loses its
    # published port on this Docker setup, leaving a healthy-looking dead API.
    Invoke-Wsl 'bash /mnt/c/gpu-guard/ollama-start.sh'
    Remove-Item -Path $stateFile -Force
    Remove-Item -Path $manualFile -Force
    $script:quietSince = Get-Date
    Write-Log 'inference resumed'
}

$script:quietSince = $null

if ($Status) {
    $gpu = Get-GpuInfo
    $api = 'unreachable'
    try { $api = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 http://100.80.203.107:11434/api/version).Content } catch { $api = 'unreachable' }
    [pscustomobject]@{
        Paused       = (Test-Path $stateFile)
        ManualPause  = (Test-Path $manualFile)
        GameProcess  = (Find-GameProcess)
        GpuUsedMb    = $gpu.UsedMb
        GpuUtilPct   = $gpu.Util
        Container    = (& wsl.exe -d $wslDistro -u root -- docker ps -a --filter name=ollama --format '{{.State}}' 2>$null)
        ApiVersion   = $api
    } | Format-List
    exit 0
}

if ($Pause)  { Set-Content -Path $manualFile -Value (Get-Date -Format o); Stop-Inference 'manual'; exit 0 }
if ($Resume) { Start-Inference; exit 0 }

Write-Log 'guard started'

# After a reboot nothing recreates the container, so bring inference up now
# unless a game already holds the GPU. Start-Inference is idempotent: it checks
# the API itself and only recreates when the endpoint is dead.
if (-not (Find-GameProcess)) {
    $alive = $false
    try { $alive = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 http://100.80.203.107:11434/api/version).StatusCode -eq 200 } catch { $alive = $false }
    if (-not $alive) {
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
