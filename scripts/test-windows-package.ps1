$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ApplePointerTestDesktop
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Rectangle { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Cursor { public int Size, Flags; public IntPtr Handle; public int X, Y; }
    [DllImport("user32.dll")] private static extern bool GetCursorInfo(ref Cursor cursor);
    public static bool MouseAvailable()
    {
        var cursor = new Cursor { Size = Marshal.SizeOf<Cursor>() };
        return GetCursorInfo(ref cursor) && cursor.Handle != IntPtr.Zero && (cursor.Flags & 1) != 0;
    }
    public static string CursorState()
    {
        var cursor = new Cursor { Size = Marshal.SizeOf<Cursor>() };
        if (!GetCursorInfo(ref cursor)) return "unavailable";
        return String.Format("flags={0}, handle={1}, position={2},{3}", cursor.Flags, cursor.Handle, cursor.X, cursor.Y);
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr FindWindow(string c, string title);
    public static IntPtr Find(string title) => FindWindow(null, title);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr window, uint command);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rectangle result);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint msg, IntPtr w, IntPtr l);
}
'@

function Wait-For([string]$Label, [scriptblock]$Condition, [int]$Timeout = 15) {
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    do {
        [System.Windows.Forms.Application]::DoEvents()
        if (& $Condition) { Write-Host $Label; return }
        Start-Sleep -Milliseconds 35
    } while ($clock.Elapsed.TotalSeconds -lt $Timeout)
    throw "Timed out: $Label"
}

$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$version = (Get-Content (Join-Path $root "VERSION") -Raw).Trim()
$release = Join-Path $root "build/release"
$installer = Join-Path $release "ApplePointer-$version-windows-x64-setup.exe"
$installed = Join-Path $env:RUNNER_TEMP "ApplePointer Package"
$install = Start-Process -FilePath $installer -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$installed`"" -Wait -PassThru
if ($install.ExitCode -ne 0) { throw "Installer failed with $($install.ExitCode)" }
$runEntry = (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "ApplePointer" -ErrorAction SilentlyContinue).ApplePointer
if ($runEntry -ne "`"$(Join-Path $installed 'ApplePointer.exe')`"") { throw "Unexpected Run entry: $runEntry" }

$form = [System.Windows.Forms.Form]::new()
$form.Text = "ApplePointer acceptance fixture"
$form.ClientSize = [System.Drawing.Size]::new(520, 310)
$form.StartPosition = "CenterScreen"
$form.TopMost = $true
$button = [System.Windows.Forms.Button]::new()
$button.Text = "Magnetic target"
$button.Bounds = [System.Drawing.Rectangle]::new(130, 100, 190, 46)
$script:clicked = $false
$button.Add_Click({ $script:clicked = $true })
$form.Controls.Add($button)
$editor = [System.Windows.Forms.TextBox]::new()
$editor.Bounds = [System.Drawing.Rectangle]::new(130, 171, 190, 27)
$form.Controls.Add($editor)
$form.Show()
[ApplePointerTestDesktop]::SetForegroundWindow($form.Handle) | Out-Null

$application = $null
$createdSettings = $false
try {
    $point = $form.PointToScreen([System.Drawing.Point]::new(24, 225))
    if (-not [ApplePointerTestDesktop]::SetCursorPos($point.X, $point.Y)) {
        throw "The Windows runner has no interactive pointer"
    }
    [ApplePointerTestDesktop]::mouse_event(1, 1, 1, 0, [UIntPtr]::Zero)
    [System.Windows.Forms.Cursor]::Current = [System.Windows.Forms.Cursors]::Arrow
    Wait-For "Windows interactive mouse available" {
        [ApplePointerTestDesktop]::MouseAvailable()
    } 5
    $settingsPath = Join-Path $env:LOCALAPPDATA "ApplePointer/settings.json"
    New-Item -ItemType Directory -Force -Path (Split-Path $settingsPath) | Out-Null
    '{"Dot":true,"DotSize":0.5,"CenterDot":true,"DotOpacity":0.7,"ArrowSize":1.2,"Contrast":1.3}' |
        Out-File -FilePath $settingsPath -NoClobber -Encoding utf8
    $createdSettings = $true
    $application = Start-Process -FilePath (Join-Path $installed "ApplePointer.exe") -PassThru
    Wait-For "Windows tray app initializes" {
        if ($application.HasExited) { throw "ApplePointer exited with $($application.ExitCode)" }
        $script:control = [ApplePointerTestDesktop]::Find("ApplePointer")
        $script:control -ne [IntPtr]::Zero
    } 30
    Wait-For "Windows overlay renders" {
        $script:overlay = [ApplePointerTestDesktop]::Find("ApplePointer Overlay")
        [ApplePointerTestDesktop]::IsWindowVisible($script:overlay)
    } 30

    $popup = [System.Windows.Forms.Form]::new()
    $popup.Text = "Topmost popup fixture"
    $popup.ClientSize = [System.Drawing.Size]::new(160, 80)
    $popup.StartPosition = "Manual"
    $popup.Location = [System.Drawing.Point]::new(10, 10)
    $popup.TopMost = $true
    $popup.Show()
    try {
        Wait-For "Windows overlay stays above new topmost popup" {
            $cursor = [ApplePointerTestDesktop]::GetWindow($script:overlay, 3)
            $steps = 0
            while ($cursor -ne [IntPtr]::Zero -and $steps -lt 64) {
                if ($cursor -eq $popup.Handle) { return $false }
                $cursor = [ApplePointerTestDesktop]::GetWindow($cursor, 3)
                $steps++
            }
            return $true
        } 10
    } finally {
        $popup.Dispose()
    }

    $point = $button.PointToScreen([System.Drawing.Point]::new(60, 20))
    [ApplePointerTestDesktop]::SetCursorPos($point.X, $point.Y) | Out-Null
    [ApplePointerTestDesktop]::mouse_event(1, 1, 0, 0, [UIntPtr]::Zero)
    Wait-For "Windows UI Automation button snaps" {
        $rectangle = New-Object ApplePointerTestDesktop+Rectangle
        [ApplePointerTestDesktop]::GetWindowRect($script:overlay, [ref]$rectangle) -and
            ($rectangle.Right - $rectangle.Left -ge 165)
    }

    [ApplePointerTestDesktop]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 60
    [ApplePointerTestDesktop]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    Wait-For "Windows click reaches the control through the overlay" { $script:clicked }

    $editor.Focus() | Out-Null
    $point = $editor.PointToScreen([System.Drawing.Point]::new(30, 10))
    [ApplePointerTestDesktop]::SetCursorPos($point.X, $point.Y) | Out-Null
    Wait-For "Windows pointer renders over text" { [ApplePointerTestDesktop]::IsWindowVisible($script:overlay) }
    [ApplePointerTestDesktop]::keybd_event(0x41, 0, 0, [UIntPtr]::Zero)
    [ApplePointerTestDesktop]::keybd_event(0x41, 0, 2, [UIntPtr]::Zero)
    Wait-For "Windows hides the pointer while text input reaches the app" {
        $editor.Text -eq "a" -and -not [ApplePointerTestDesktop]::IsWindowVisible($script:overlay)
    }
    $point = $form.PointToScreen([System.Drawing.Point]::new(40, 225))
    [ApplePointerTestDesktop]::SetCursorPos($point.X, $point.Y) | Out-Null
    Wait-For "Windows pointer wakes on motion" { [ApplePointerTestDesktop]::IsWindowVisible($script:overlay) }
    Wait-For "Windows idle timer hides the pointer" { -not [ApplePointerTestDesktop]::IsWindowVisible($script:overlay) }
    [ApplePointerTestDesktop]::SetCursorPos($point.X + 10, $point.Y) | Out-Null
    Wait-For "Windows pointer wakes from idle" { [ApplePointerTestDesktop]::IsWindowVisible($script:overlay) }

    [ApplePointerTestDesktop]::PostMessage($script:control, 0x312, [IntPtr]1, [IntPtr]::Zero) | Out-Null
    Wait-For "Windows disable hides the overlay" {
        -not [ApplePointerTestDesktop]::IsWindowVisible($script:overlay)
    }
    [ApplePointerTestDesktop]::PostMessage($script:control, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    Wait-For "Windows process exits" { $application.HasExited }
    $saved = Get-Content -Raw $settingsPath | ConvertFrom-Json
    if ($saved.ArrowSize -ne 1.2 -or $saved.Contrast -ne 1.3 -or $saved.Enabled -ne $false) {
        throw "Pointer preferences did not survive upgrade"
    }
    foreach ($obsolete in "Dot", "DotSize", "DotOpacity", "CenterDot") {
        if ($saved.PSObject.Properties.Name -contains $obsolete) { throw "Saved obsolete preference $obsolete" }
    }
    if ($application.ExitCode -ne 0) { throw "ApplePointer exited with $($application.ExitCode)" }
} catch {
    Write-Host "App window: $script:control; overlay window: $script:overlay"
    Write-Host "Cursor $([ApplePointerTestDesktop]::CursorState())"
    if ($application -and $application.HasExited) {
        Write-Host "Application exit code: $($application.ExitCode)"
        Get-WinEvent -FilterHashtable @{ LogName = "Application"; ProviderName = ".NET Runtime";
            StartTime = (Get-Date).AddMinutes(-3) } -ErrorAction SilentlyContinue |
            Where-Object Message -Match "ApplePointer.exe" | Select-Object -First 1 -ExpandProperty Message
    }
    throw
} finally {
    if ($application -and !$application.HasExited) {
        $application.Kill()
        $application.WaitForExit()
    }
    if ($createdSettings) { Remove-Item -LiteralPath $settingsPath -ErrorAction SilentlyContinue }
    $form.Dispose()
    $uninstall = Join-Path $installed "unins000.exe"
    if (Test-Path $uninstall) {
        $result = Start-Process -FilePath $uninstall -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART" -Wait -PassThru
        if ($result.ExitCode -ne 0) { throw "Uninstaller failed with $($result.ExitCode)" }
        if (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "ApplePointer" -ErrorAction SilentlyContinue) {
            throw "Uninstaller left Run entry behind"
        }
        Write-Host "Windows package uninstalls"
    }
}
