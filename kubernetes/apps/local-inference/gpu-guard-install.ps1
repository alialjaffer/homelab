$ErrorActionPreference = 'Continue'
# Installs the native Windows inference stack and the GPU handover guard.
# Run as administrator. Idempotent.
#
# Inference is llama.cpp's llama-server (llama-server.exe), not Ollama: the
# Qwen4-35B-A3B reference config needs --n-cpu-moe, --cache-type-k/v, mmap
# loading and -ot expert overrides, none of which Ollama exposes.

$llamaBin = 'D:\llcpp\llama-server.exe'
$model    = 'D:\q4dl\model.gguf'
if (-not (Test-Path $llamaBin)) { Write-Output "missing $llamaBin"; exit 1 }
if (-not (Test-Path $model))   { Write-Output "missing $model"; exit 1 }

New-Item -ItemType Directory -Force -Path 'C:\gpu-guard' | Out-Null

# Serve wrapper, copied from the GitOps repo. SYSTEM tasks get no user
# environment, so the wrapper sets everything explicitly and restarts the
# server if it ever exits.
Copy-Item 'C:\gpu-guard\llama-serve.cmd' 'C:\gpu-guard\llama-serve.cmd' -Force -ErrorAction SilentlyContinue

# OllamaServe is retired; leave it unregistered so it cannot take 11434 back.
Get-ScheduledTask -TaskName OllamaServe -ErrorAction SilentlyContinue |
    Unregister-ScheduledTask -Confirm:$false
Write-Output 'OllamaServe task removed'

Get-ScheduledTask -TaskName LlamaServe -ErrorAction SilentlyContinue |
    Unregister-ScheduledTask -Confirm:$false
Register-ScheduledTask -TaskName LlamaServe `
    -Action (New-ScheduledTaskAction -Execute 'C:\gpu-guard\llama-serve.cmd') `
    -Trigger (New-ScheduledTaskTrigger -AtStartup) `
    -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) `
    -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable) -Force | Out-Null
Write-Output 'LlamaServe task registered'

# Firewall: LAN only. The cluster reaches this host over 192.168.8.0/24.
# 20128, not 11434: tailscaled binds the tailnet address at 11434.
foreach ($n in @('Ollama 11434 (lan)', 'Llama 20128 (lan)')) {
    Get-NetFirewallRule -DisplayName $n -ErrorAction SilentlyContinue | Remove-NetFirewallRule
}
New-NetFirewallRule -DisplayName 'Llama 20128 (lan)' -Direction Inbound -Action Allow `
    -Protocol TCP -LocalPort 20128 -RemoteAddress 192.168.8.0/24 -Profile Any | Out-Null
Write-Output 'firewall rule "Llama 20128 (lan)" set'

# GPU handover guard.
$guard = 'C:\gpu-guard\gpu-guard.ps1'
if (Test-Path $guard) {
    Copy-Item $guard "$env:ProgramData\gpu-guard\gpu-guard.ps1" -Force -ErrorAction SilentlyContinue
    Get-ScheduledTask -TaskName GpuGuard -ErrorAction SilentlyContinue |
        Unregister-ScheduledTask -Confirm:$false
    # -AtLogOn as well as -AtStartup: the guard is a long-running loop, and a
    # re-registration while it is already running leaves it stopped until the
    # next boot. The extra trigger plus the explicit start below means it is
    # always live after this script runs.
    Register-ScheduledTask -TaskName GpuGuard `
        -Action (New-ScheduledTaskAction -Execute 'powershell.exe' `
            -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\gpu-guard\gpu-guard.ps1') `
        -Trigger @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn)) `
        -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
            -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable) -Force | Out-Null
    Start-ScheduledTask -TaskName GpuGuard -ErrorAction SilentlyContinue
    Write-Output 'GpuGuard task registered and started'
}
