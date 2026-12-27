# Run in PowerShell as administrator, with the ethernet cable plugged in:
#   powershell -ExecutionPolicy Bypass -File install.ps1
param([string]$Distro = 'Ubuntu')
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

# --- Ethernet ---
$nics = @(Get-NetAdapter -Physical | Where-Object { $_.Status -eq 'Up' -and $_.PhysicalMediaType -eq '802.3' })
if ($nics.Count -eq 0) { throw 'No connected ethernet adapter found. Plug in the cable and run this again.' }
$nic = $nics[0]
if ($nics.Count -gt 1) {
    $nics | Format-Table ifIndex, Name, InterfaceDescription, MacAddress | Out-Host
    $index = Read-Host 'More than one adapter is connected. Type the ifIndex of the one to wake'
    $nic = $nics | Where-Object { "$($_.ifIndex)" -eq $index }
    if (-not $nic) { throw 'No adapter has that number.' }
}
Write-Host "Using $($nic.InterfaceDescription) ($($nic.MacAddress))"

$pi = (Read-Host 'Pi address').Trim()
$key = (Read-Host 'Key').Trim()
if ($pi -notmatch '^[A-Za-z0-9.-]+$') { throw 'That is not a valid address.' }
if ($key -cnotmatch '^[0-9a-f]{64}$') { throw 'The key should be 64 letters and digits.' }

# --- Let the network card wake the PC. Names differ by driver, so try each one. ---
$wake = @(
    { Set-NetAdapterPowerManagement -Name $nic.Name -WakeOnMagicPacket Enabled -NoRestart }
    { Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword '*WakeOnMagicPacket' -RegistryValue 1 -NoRestart }
    { Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword 'S5WakeOnLan' -RegistryValue 1 -NoRestart }
)
$worked = 0
foreach ($step in $wake) { try { & $step; $worked++ } catch { Write-Verbose "$_" } }
powercfg.exe /deviceenablewake "$($nic.InterfaceDescription)"
if ($worked -eq 0) { Write-Warning 'Could not turn on Wake-on-LAN in the driver. Check it in Device Manager.' }

# --- Fast Startup blocks waking after a shutdown. Idle sleep would cut Claude off. ---
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' HiberbootEnabled 0 -Type DWord
powercfg.exe /change standby-timeout-ac 0
powercfg.exe /change hibernate-timeout-ac 0

# --- Agent. The folder is admin-only because SYSTEM runs what is in it. ---
$folder = Join-Path $env:ProgramFiles 'pcswitch'
New-Item -ItemType Directory -Force $folder | Out-Null
icacls.exe $folder /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE) { throw 'Could not protect the pcswitch folder.' }
Copy-Item "$PSScriptRoot\agent.ps1" $folder -Force
Unblock-File "$folder\agent.ps1"
@{ pi = $pi; key = $key; mac = $nic.MacAddress } | ConvertTo-Json | Set-Content "$folder\config.json" -Encoding Ascii

$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
    -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1)

$agent = New-ScheduledTaskAction -Execute "$PSHOME\powershell.exe" `
    -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$folder\agent.ps1`""
Stop-ScheduledTask 'pcswitch agent' -ErrorAction SilentlyContinue
Register-ScheduledTask 'pcswitch agent' -Force -Action $agent -Settings $settings `
    -Trigger (New-ScheduledTaskTrigger -AtStartup) -User 'SYSTEM' -RunLevel Highest | Out-Null
Start-ScheduledTask 'pcswitch agent'

# --- Ubuntu. Runs as you, before you sign in, so Windows has to store your password. ---
$user = "$env:USERDOMAIN\$env:USERNAME"
Write-Host "`nWindows needs the password for $user to start Ubuntu before anyone signs in."
Write-Host 'Use the account password, not your PIN. Windows keeps it in its own credential store.'
$credential = Get-Credential -UserName $user -Message 'Windows account password (not the PIN)'
$ubuntu = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wsl.exe" `
    -Argument "-d $Distro --exec bash -lc `"exec ~/.local/bin/pcswitch-session`""
# The sign-in trigger is a second chance if WSL refuses to start before sign-in.
$triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn -User $user))
Stop-ScheduledTask 'pcswitch ubuntu' -ErrorAction SilentlyContinue
Register-ScheduledTask 'pcswitch ubuntu' -Force -Action $ubuntu -Settings $settings -Trigger $triggers `
    -User $credential.UserName -Password $credential.GetNetworkCredential().Password | Out-Null
Start-ScheduledTask 'pcswitch ubuntu'

Write-Host "`nDone. The page on your phone should say 'PC is on' within a few seconds."
