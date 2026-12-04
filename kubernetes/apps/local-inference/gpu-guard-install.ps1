$ErrorActionPreference = 'Continue'
# Installs the native Windows inference stack and the GPU handover guard.
# Run as administrator. Idempotent.

$ErrorActionPreference = 'Continue'
$ollamaBin = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
if (-not (Test-Path $ollamaBin)) {
    Write-Output "missing $ollamaBin — install Ollama (winget install Ollama.Ollama) first"
    exit 1
}

# Model store on a fixed path so the SYSTEM task and the user CLI agree.
$models = 'C:\ollama\models'
New-Item -ItemType Directory -Force -Path $models | Out-Null
New-Item -ItemType Directory -Force -Path 'C:\gpu-guard' | Out-Null

# Serve wrapper: SYSTEM tasks get no user environment, so every variable is
# set here explicitly.
$cmd = @"
@echo off
set OLLAMA_HOST=0.0.0.0:11434
set OLLAMA_MODELS=$models
set OLLAMA_KEEP_ALIVE=120s
set OLLAMA_MAX_LOADED_MODELS=1
set OLLAMA_NUM_PARALLEL=1
set OLLAMA_FLASH_ATTENTION=1
"$ollamaBin" serve >> C:\gpu-guard\ollama-serve.log 2>&1
"@
Set-Content -Path 'C:\gpu-guard\ollama-serve.cmd' -Value $cmd -Encoding ASCII

# Native server, machine-wide, at boot.
Get-ScheduledTask -TaskName OllamaServe -ErrorAction SilentlyContinue |
    Unregister-ScheduledTask -Confirm:$false
Register-ScheduledTask -TaskName OllamaServe `
    -Action (New-ScheduledTaskAction -Execute 'C:\gpu-guard\ollama-serve.cmd') `
    -Trigger (New-ScheduledTaskTrigger -AtStartup) `
    -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) `
    -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable) -Force | Out-Null
Write-Output 'OllamaServe task registered'

# Firewall: LAN only. The cluster reaches this host over 192.168.8.0/24.
Get-NetFirewallRule -DisplayName 'Ollama 11434 (lan)' -ErrorAction SilentlyContinue |
    Remove-NetFirewallRule
New-NetFirewallRule -DisplayName 'Ollama 11434 (lan)' -Direction Inbound -Action Allow `
    -Protocol TCP -LocalPort 11434 -RemoteAddress 192.168.8.0/24 -Profile Any | Out-Null
Write-Output 'firewall rule "Ollama 11434 (lan)" set'

# GPU handover guard.
$guard = 'C:\gpu-guard\gpu-guard.ps1'
if (Test-Path $guard) {
    Copy-Item $guard "$env:ProgramData\gpu-guard\gpu-guard.ps1" -Force -ErrorAction SilentlyContinue
    Get-ScheduledTask -TaskName GpuGuard -ErrorAction SilentlyContinue |
        Unregister-ScheduledTask -Confirm:$false
    Register-ScheduledTask -TaskName GpuGuard `
        -Action (New-ScheduledTaskAction -Execute 'powershell.exe' `
            -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\gpu-guard\gpu-guard.ps1') `
        -Trigger (New-ScheduledTaskTrigger -AtStartup) `
        -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
            -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable) -Force | Out-Null
    Write-Output 'GpuGuard task registered'
}
