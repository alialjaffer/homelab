# Install the GPU handover guard as a SYSTEM scheduled task at boot.
# Run once from an elevated PowerShell:
#   powershell -ExecutionPolicy Bypass -File gpu-guard-install.ps1

$ErrorActionPreference = 'Stop'
$dir = 'C:\gpu-guard'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Copy-Item -Path (Join-Path $PSScriptRoot 'gpu-guard.ps1') -Destination (Join-Path $dir 'gpu-guard.ps1') -Force

$action  = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dir\gpu-guard.ps1`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)

Register-ScheduledTask -TaskName 'GpuGuard' -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings -Force | Out-Null

Start-ScheduledTask -TaskName 'GpuGuard'
Write-Host 'GpuGuard installed and started.'
Write-Host "Log: $env:ProgramData\gpu-guard\gpu-guard.log"
