# Adds the quick controls. Run in PowerShell as administrator, after install.ps1:
#   powershell -ExecutionPolicy Bypass -File install-quick.ps1
# Fine to run twice. Delete the 'pcswitch quick controls' task to remove it.
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

$folder = Join-Path $env:ProgramFiles 'pcswitch'
if (-not (Test-Path "$folder\config.json")) { throw 'Run install.ps1 first.' }

# Remove the first version of the sound buttons, which ran in a window you could close by accident.
if (Get-ScheduledTask 'pcswitch media keys' -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask 'pcswitch media keys'
    Unregister-ScheduledTask 'pcswitch media keys' -Confirm:$false
}
$old = Join-Path $env:ProgramFiles 'pcswitch-media'
if (Test-Path $old) { Remove-Item $old -Recurse -Force }

$task = 'pcswitch quick controls'
Stop-ScheduledTask $task -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe' AND CommandLine LIKE '%quick-controls.ps1%'" |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Copy-Item "$PSScriptRoot\quick-controls.ps1" $folder -Force
Unblock-File "$folder\quick-controls.ps1"

# It has to run while you're signed in, since that's where your sound and windows are.
# It needs admin to read the key, and --headless so there's no window to close by accident.
$user = "$env:USERDOMAIN\$env:USERNAME"
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
    -Argument "--headless `"$PSHOME\powershell.exe`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$folder\quick-controls.ps1`""
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
    -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1)
# The second trigger restarts it within 5 minutes if it ever stops.
$triggers = @(
    (New-ScheduledTaskTrigger -AtLogOn -User $user),
    (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5))
)
Register-ScheduledTask $task -Force -Action $action -Settings $settings `
    -Trigger $triggers `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest) | Out-Null
Start-ScheduledTask $task

Start-Sleep 6
if ((Get-ScheduledTask $task).State -eq 'Running') { Write-Host "`nDone. Open your page and press 'Quick controls'." }
else { Write-Warning "The helper stopped. Result code: $((Get-ScheduledTaskInfo $task).LastTaskResult)" }
