# Runs while you are signed in. Waits for button presses from the page and carries
# them out: volume, mute, play/pause, lock, close all windows.
param([string]$ConfigPath = "$PSScriptRoot\config.json")
$ErrorActionPreference = 'Stop'
$config = Get-Content -Raw $ConfigPath | ConvertFrom-Json
$path = '/pc/quick'
$url = "http://$($config.pi):8081$path"

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
class DeviceEnumerator { }

[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int flow, int states, out IntPtr devices);
    [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IDevice device);
}

[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IDevice {
    [PreserveSig] int Activate(ref Guid id, int context, IntPtr options, [MarshalAs(UnmanagedType.IUnknown)] out object result);
}

// Every method up to the last one used has to be listed, in Windows' own order.
[ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IVolume {
    [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
    [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
    [PreserveSig] int GetChannelCount(out uint count);
    [PreserveSig] int SetMasterVolumeLevel(float level, IntPtr source);
    [PreserveSig] int SetMasterVolumeLevelScalar(float level, IntPtr source);
    [PreserveSig] int GetMasterVolumeLevel(out float level);
    [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
    [PreserveSig] int SetChannelVolumeLevel(uint channel, float level, IntPtr source);
    [PreserveSig] int SetChannelVolumeLevelScalar(uint channel, float level, IntPtr source);
    [PreserveSig] int GetChannelVolumeLevel(uint channel, out float level);
    [PreserveSig] int GetChannelVolumeLevelScalar(uint channel, out float level);
    [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, IntPtr source);
    [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
}

public static class Quick {
    // The current default speakers, looked up each time because they can change.
    static IVolume Speakers() {
        IDevice device;
        object volume;
        Guid id = typeof(IVolume).GUID;
        IDeviceEnumerator devices = (IDeviceEnumerator)(object)new DeviceEnumerator();
        if (devices.GetDefaultAudioEndpoint(0, 1, out device) != 0) return null;
        if (device.Activate(ref id, 23, IntPtr.Zero, out volume) != 0) return null;
        return (IVolume)volume;
    }

    public static int Volume() {
        IVolume speakers = Speakers();
        float level;
        if (speakers == null || speakers.GetMasterVolumeLevelScalar(out level) != 0) return -1;
        return (int)Math.Round(level * 100);
    }

    public static bool Muted() {
        IVolume speakers = Speakers();
        bool muted;
        return speakers != null && speakers.GetMute(out muted) == 0 && muted;
    }

    public static void ChangeVolume(int steps) {
        IVolume speakers = Speakers();
        if (speakers == null) return;
        int next = Math.Max(0, Math.Min(100, Volume() + steps));
        Marshal.ThrowExceptionForHR(speakers.SetMasterVolumeLevelScalar(next / 100f, IntPtr.Zero));
        if (steps > 0) speakers.SetMute(false, IntPtr.Zero);
    }

    public static void ToggleMute() {
        IVolume speakers = Speakers();
        if (speakers != null) Marshal.ThrowExceptionForHR(speakers.SetMute(!Muted(), IntPtr.Zero));
    }

    [DllImport("user32.dll")]
    static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);

    public static void PlayPause() {
        keybd_event(0xB3, 0, 1, UIntPtr.Zero);
        keybd_event(0xB3, 0, 3, UIntPtr.Zero);
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool LockWorkStation();

    public static void Lock() {
        if (!LockWorkStation()) throw new System.ComponentModel.Win32Exception();
    }

    delegate bool WindowCallback(IntPtr window, IntPtr extra);
    [DllImport("user32.dll")] static extern bool EnumWindows(WindowCallback callback, IntPtr extra);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr window, uint relation);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder name, int size);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);

    // The same windows Alt+Tab shows. WM_CLOSE is what the X button sends, so apps can still ask to save.
    public static void CloseWindows() {
        EnumWindows(delegate(IntPtr window, IntPtr extra) {
            int cloaked;
            StringBuilder name = new StringBuilder(256);
            GetClassName(window, name, name.Capacity);
            string type = name.ToString();
            bool shell = type == "Progman" || type == "WorkerW" || type == "Shell_TrayWnd" || type == "Shell_SecondaryTrayWnd";
            bool tool = (GetWindowLong(window, -20) & 0x80) != 0;
            bool owned = GetWindow(window, 4) != IntPtr.Zero;
            bool hidden = DwmGetWindowAttribute(window, 14, out cloaked, 4) == 0 && cloaked != 0;
            if (IsWindowVisible(window) && !shell && !tool && !owned && !hidden && GetWindowTextLength(window) > 0)
                PostMessage(window, 0x0010, IntPtr.Zero, IntPtr.Zero);
            return true;
        }, IntPtr.Zero);
    }
}
'@

function Get-Signature([string]$Body) {
    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    try {
        $hmac.Key = [Text.Encoding]::UTF8.GetBytes($config.key)
        $bytes = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes("$path`n$Body"))
        return ([BitConverter]::ToString($bytes) -replace '-', '').ToLower()
    } finally { $hmac.Dispose() }
}

$done = 0
$problem = ''
while ($true) {
    try {
        $nonce = [guid]::NewGuid().ToString()
        $body = @{ done = $done; nonce = $nonce; volume = [Quick]::Volume(); muted = [Quick]::Muted(); error = $problem } | ConvertTo-Json -Compress
        # The Pi answers when a button is pressed, or after 20 seconds.
        $reply = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Body ([Text.Encoding]::UTF8.GetBytes($body)) `
            -ContentType 'application/json' -Headers @{ 'X-Signature' = (Get-Signature $body) } -TimeoutSec 30
        $signature = [string]($reply.Headers['X-Signature'] | Select-Object -First 1)
        if ($signature -cne (Get-Signature $reply.Content)) { throw 'The reply has a bad signature.' }
        $press = $reply.Content | ConvertFrom-Json
        if ($press.nonce -cne $nonce) { throw 'The reply is not for this request.' }
        $done = $press.id
        $problem = ''
        try { switch ($press.action) {
            'volume_up' { [Quick]::ChangeVolume(5) }
            'volume_down' { [Quick]::ChangeVolume(-5) }
            'mute' { [Quick]::ToggleMute() }
            'play' { [Quick]::PlayPause() }
            'lock' { [Quick]::Lock() }
            'close_windows' { [Quick]::CloseWindows() }
        } } catch { $problem = $_.Exception.GetBaseException().Message }
    } catch {
        # Expected while the network or the Pi is down. Keep trying.
        Write-Warning "$_"
        Start-Sleep -Seconds 3
    }
}
