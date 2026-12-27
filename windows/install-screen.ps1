# Adds the live screen. Run in PowerShell as administrator, after install.ps1:
#   powershell -ExecutionPolicy Bypass -File install-screen.ps1
# Safe to run again. To remove it, uninstall UltraVNC.
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

$agentFolder = Join-Path $env:ProgramFiles 'pcswitch'
if (-not (Test-Path "$agentFolder\config.json")) { throw 'Run install.ps1 first.' }
$config = Get-Content -Raw "$agentFolder\config.json" | ConvertFrom-Json
$pi = @([Net.Dns]::GetHostAddresses($config.pi) | Where-Object { $_.AddressFamily -eq 'InterNetwork' })[0]
if (-not $pi) { throw "Can't find the Pi's address." }
$pi = $pi.IPAddressToString

# --- UltraVNC shows the screen. It is a Windows service, so it also works at the sign-in screen. ---
function Find-Vnc {
    $entry = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Ultravnc2_is1' -ErrorAction SilentlyContinue
    if ($entry) {
        $exe = Join-Path $entry.InstallLocation 'winvnc.exe'
        if (Test-Path $exe) { $exe }
    }
}
$vnc = Find-Vnc
if (-not $vnc) {
    Write-Host 'Installing UltraVNC ...'
    # Only the server, and not started yet: it has no settings or firewall limit so far.
    winget install --id uvncbvba.UltraVNC --exact --source winget --architecture x64 `
        --accept-package-agreements --accept-source-agreements `
        --override '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /COMPONENTS="UltraVNC_Server" /TASKS="installservice"'
    $vnc = Find-Vnc
    if (-not $vnc) { throw 'UltraVNC did not install.' }
}
if ([version](Get-Item $vnc).VersionInfo.FileVersion.Replace(',', '.').Replace(' ', '') -lt [version]'1.8') {
    throw 'This needs UltraVNC 1.8 or newer. Uninstall the old one and run this again.'
}
if (-not (Get-Service uvnc_service -ErrorAction SilentlyContinue)) {
    Start-Process $vnc -ArgumentList '-install' -Wait
}
Stop-Service uvnc_service -Force -ErrorAction SilentlyContinue

# --- Firewall: only the Pi may connect. UltraVNC's own rules let anyone try. ---
Get-NetFirewallApplicationFilter -Program $vnc -ErrorAction SilentlyContinue | Get-NetFirewallRule |
    Where-Object { $_.Direction -eq 'Inbound' } | Remove-NetFirewallRule
Remove-NetFirewallRule -Name 'pcswitch-screen' -ErrorAction SilentlyContinue
New-NetFirewallRule -Name 'pcswitch-screen' -DisplayName 'pcswitch screen (only the Pi)' -Direction Inbound `
    -Action Allow -Program $vnc -Protocol TCP -LocalPort 5900 -RemoteAddress $pi | Out-Null

# --- Password: worked out from the shared key, the same way as on the Pi, so nobody has to type it. ---
$hmac = New-Object Security.Cryptography.HMACSHA256 (, [Text.Encoding]::UTF8.GetBytes($config.key))
$password = [Convert]::ToBase64String($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes('screen')))
$password = $password.Replace('+', 'x').Replace('/', 'y').Substring(0, 8)
# UltraVNC stores passwords scrambled with a fixed, public key, so its file is made admin-only below.
$des = [Security.Cryptography.DES]::Create()
$des.Mode = 'ECB'
$des.Padding = 'None'
$des.Key = [byte[]](0xE8, 0x4A, 0xD6, 0x60, 0xC4, 0x72, 0x1A, 0xE0)
$stored = $des.CreateEncryptor().TransformFinalBlock([Text.Encoding]::ASCII.GetBytes($password), 0, 8)
$checksum = ($stored | Measure-Object -Sum).Sum -band 0xFF
$stored = (@($stored) + $checksum | ForEach-Object { $_.ToString('X2') }) -join ''

$folder = Join-Path $env:ProgramData 'UltraVNC'
New-Item -ItemType Directory -Force $folder | Out-Null
icacls.exe $folder /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE) { throw 'Could not protect the UltraVNC settings.' }
@"
[UltraVNC]
passwd=$stored
[admin]
AuthRequired=1
MSLogonRequired=0
UseDSMPlugin=0
SocketConnect=1
AutoPortSelect=0
PortNumber=5900
HTTPConnect=0
FileTransferEnabled=0
AllowLoopback=0
QueryIfNoLogon=0
QueryAccept=0
QuerySetting=2
ConnectPriority=0
InputsEnabled=1
LocalInputsDisabled=0
BlankMonitorEnabled=0
RemoveWallpaper=0
primary=1
secondary=0
[poll]
MaxFPS=15
"@ | Set-Content "$folder\ultravnc.ini" -Encoding Ascii

# Lets the page's Ctrl Alt Del button work.
$policy = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
Set-ItemProperty $policy SoftwareSASGeneration 1 -Type DWord
Set-Service uvnc_service -StartupType Automatic
Start-Service uvnc_service

# --- The agent now also tells the Pi which address the PC has. ---
Copy-Item "$PSScriptRoot\agent.ps1" $agentFolder -Force
Unblock-File "$agentFolder\agent.ps1"
Stop-ScheduledTask 'pcswitch agent'
Start-ScheduledTask 'pcswitch agent'

Start-Sleep 5
$listening = Get-NetTCPConnection -LocalPort 5900 -State Listen -ErrorAction SilentlyContinue
Write-Host ''
if ($listening) { Write-Host "Done. Only the Pi ($pi) can connect. Open your page and press 'See the screen'." }
else { Write-Warning 'Installed, but the screen service is not answering yet. Restart the PC and try the page.' }
