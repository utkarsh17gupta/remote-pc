# Starts with Windows and asks the Pi every 5 seconds if it should shut down.
param([string]$ConfigPath = "$PSScriptRoot\config.json", [switch]$DryRun, [switch]$Once)
$ErrorActionPreference = 'Stop'
$config = Get-Content -Raw $ConfigPath | ConvertFrom-Json
$path = '/pc/poll'
$url = "http://$($config.pi):8081$path"

function Get-Signature([string]$Body) {
    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    try {
        $hmac.Key = [Text.Encoding]::UTF8.GetBytes($config.key)
        $bytes = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes("$path`n$Body"))
        return ([BitConverter]::ToString($bytes) -replace '-', '').ToLower()
    } finally { $hmac.Dispose() }
}

while ($true) {
    try {
        $nonce = [guid]::NewGuid().ToString()
        # The Pi uses the time to ignore old messages that someone resends.
        $sent = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $body = @{ mac = $config.mac; nonce = $nonce; sent = $sent } | ConvertTo-Json -Compress
        $reply = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Body $body `
            -ContentType 'application/json' -Headers @{ 'X-Signature' = (Get-Signature $body) } -TimeoutSec 5
        $signature = [string]($reply.Headers['X-Signature'] | Select-Object -First 1)
        if ($signature -cne (Get-Signature $reply.Content)) { throw 'The reply has a bad signature.' }
        $answer = $reply.Content | ConvertFrom-Json
        if ($answer.nonce -cne $nonce) { throw 'The reply is not for this request.' }

        if ($DryRun) { Write-Output "command: $($answer.command)" }
        elseif ($answer.command -eq 'shutdown') { shutdown.exe /s /t 5 /c "Turned off from your phone" }
        elseif ($answer.command -eq 'hibernate') { shutdown.exe /h }
    } catch {
        # This happens when the network or the Pi is down, so keep trying.
        Write-Warning "$_"
    }
    if ($Once) { break }
    Start-Sleep -Seconds 5
}
