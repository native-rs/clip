# Run on a disposable, interactive Windows desktop. Uses demo data, isolated settings
# and actual mouse input; does not launch the clipboard listener or modify the real profile.
[CmdletBinding()]
param(
    [string]$Executable = 'target/release/rust-clipboard.exe',
    [ValidateSet('light','dark')][string]$Theme = 'light',
    [string]$OutputDirectory = 'target/clip-window-check',
    [switch]$RequireClientFit
)
$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $Executable).Path
$out = (New-Item -ItemType Directory -Force $OutputDirectory).FullName
$testProfile = New-Item -ItemType Directory -Force (Join-Path $out "profile-$([Guid]::NewGuid())")
$oldProfile = $env:LOCALAPPDATA
$oldTest = $env:BUFFER_TEST_DIR

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ClipChromeSmoke {
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int x,y; }
    [StructLayout(LayoutKind.Sequential)] public struct Box { public int left,top,right,bottom; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Box box);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd,out Box box);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hwnd,ref Point point);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern int GetWindowRgnBox(IntPtr hwnd,out Box box);
    [DllImport("user32.dll")] public static extern IntPtr GetWindowLongPtrW(IntPtr hwnd,int index);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd,int attribute,out Box box,int size);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint x,uint y,uint data,UIntPtr extra);
    public static bool Hits(IntPtr hwnd,int x,int y) { return WindowFromPoint(new Point {x=x,y=y}) == hwnd; }
}
'@

function Wait-Until([scriptblock]$condition,[string]$failure) {
    $deadline = (Get-Date).AddSeconds(10)
    do {
        if (& $condition) { return }
        Start-Sleep -Milliseconds 80
    } while ((Get-Date) -lt $deadline)
    throw $failure
}
function Read-Chrome([IntPtr]$hwnd) {
    $outer = New-Object ClipChromeSmoke+Box
    $client = New-Object ClipChromeSmoke+Box
    $dwm = New-Object ClipChromeSmoke+Box
    $region = New-Object ClipChromeSmoke+Box
    $origin = New-Object ClipChromeSmoke+Point
    if (![ClipChromeSmoke]::GetWindowRect($hwnd,[ref]$outer) -or
        ![ClipChromeSmoke]::GetClientRect($hwnd,[ref]$client) -or
        ![ClipChromeSmoke]::ClientToScreen($hwnd,[ref]$origin)) { throw 'Cannot measure Clip HWND' }
    $hasFrame = [ClipChromeSmoke]::DwmGetWindowAttribute($hwnd,9,[ref]$dwm,16) -eq 0
    $regionKind = [ClipChromeSmoke]::GetWindowRgnBox($hwnd,[ref]$region)
    $outer = [ordered]@{x=$outer.left;y=$outer.top;width=($outer.right-$outer.left);height=($outer.bottom-$outer.top)}
    $client = [ordered]@{x=$origin.x;y=$origin.y;width=$client.right;height=$client.bottom}
    $pixel = New-Object System.Drawing.Bitmap 1,4
    $graphics = [System.Drawing.Graphics]::FromImage($pixel)
    try {
        $graphics.CopyFromScreen($client.x+[int]($client.width/2),$client.y+$client.height-5,0,0,$pixel.Size)
        $footerBottomColors = @(0..3 | ForEach-Object { '{0:x8}' -f $pixel.GetPixel(0,$_).ToArgb() })
    } finally { $graphics.Dispose(); $pixel.Dispose() }
    $leftHit = [ClipChromeSmoke]::Hits($hwnd,$client.x-2,$client.y+[int]($client.height/2))
    $rightHit = [ClipChromeSmoke]::Hits($hwnd,$client.x+$client.width+1,$client.y+[int]($client.height/2))
    $bottomHit = [ClipChromeSmoke]::Hits($hwnd,$client.x+[int]($client.width/2),$client.y+$client.height+1)
    [pscustomobject]@{
        hwnd = $hwnd.ToString(); dpi = [ClipChromeSmoke]::GetDpiForWindow($hwnd)
        style = '{0:x}' -f [ClipChromeSmoke]::GetWindowLongPtrW($hwnd,-16).ToInt64()
        exStyle = '{0:x}' -f [ClipChromeSmoke]::GetWindowLongPtrW($hwnd,-20).ToInt64()
        outer = $outer; client = $client
        dwm = if ($hasFrame) { @($dwm.left,$dwm.top,$dwm.right,$dwm.bottom) } else { $null }
        regionRelativeToOuter = if ($regionKind -ne 0) { @($region.left,$region.top,$region.right,$region.bottom) } else { $null }
        footerBottomColors = $footerBottomColors
        clipInterceptsOutsideClient = @($leftHit,$rightHit,$bottomHit)
    }
}
function Save-EdgeFrame($chrome,[string]$name) {
    $o = $chrome.outer
    # Extra margin makes a fringe distinguishable from pixels inside the client.
    $image = New-Object System.Drawing.Bitmap ($o.width+48),($o.height+48)
    $graphics = [System.Drawing.Graphics]::FromImage($image)
    try {
        $graphics.CopyFromScreen($o.x-24,$o.y-24,0,0,$image.Size)
        $image.Save((Join-Path $out "$Theme-$name.png"),[System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $graphics.Dispose(); $image.Dispose() }
}
function Start-Preview {
    $p = Start-Process $exe -ArgumentList '--preview' -PassThru
    try {
        Wait-Until {
            $p.Refresh()
            if ($p.HasExited) { throw "Clip exited ($($p.ExitCode))" }
            $p.MainWindowHandle -ne [IntPtr]::Zero -and [ClipChromeSmoke]::IsWindowVisible($p.MainWindowHandle)
        } 'Clip panel not visible'
        if (!$shell.AppActivate($p.Id)) { throw 'Cannot focus Clip panel' }
        Wait-Until { [ClipChromeSmoke]::GetForegroundWindow() -eq $p.MainWindowHandle } 'Foreground is not Clip'
        return $p
    } catch { if (!$p.HasExited) { $p.Kill() }; throw }
}
function Move-Cursor([IntPtr]$hwnd,[int]$x,[int]$y) {
    if ([ClipChromeSmoke]::GetForegroundWindow() -ne $hwnd) { throw 'Refusing mouse input to a different app' }
    if (![ClipChromeSmoke]::SetCursorPos($x,$y)) { throw 'Cannot position pointer' }
}
function Click-Control($chrome,[int]$x,[int]$y) {
    $hwnd = [IntPtr]([Int64]$chrome.hwnd)
    Move-Cursor $hwnd $x $y
    Start-Sleep -Milliseconds 120
    [ClipChromeSmoke]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    [ClipChromeSmoke]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 140
}

$previousDpi = [ClipChromeSmoke]::SetThreadDpiAwarenessContext([IntPtr](-4))
$p = $null
$p2 = $null
try {
    $env:LOCALAPPDATA = $testProfile.FullName
    $env:BUFFER_TEST_DIR = Join-Path $testProfile.FullName 'clipboard'
    $core = New-Item -ItemType Directory -Force (Join-Path $testProfile.FullName 'native/core')
    @{schema=1;shared=@{theme=$Theme;notifications=$false};shortcuts=@{}} | ConvertTo-Json -Compress |
        Set-Content -Encoding utf8NoBOM (Join-Path $core 'settings.v1.json')
    $shell = New-Object -ComObject WScript.Shell
    $p = Start-Preview
    $hwnd = $p.MainWindowHandle
    $before = Read-Chrome $hwnd
    $before | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8NoBOM (Join-Path $out "$Theme-before-geometry.json")
    $scale = $before.dpi / 96.0
    $x = $before.client.x + [int](180*$scale)
    $y = $before.client.y + [int](22*$scale)
    $dx = -[int](112*$scale)
    $dy = -[int](78*$scale)

    Save-EdgeFrame $before 'before'
    Move-Cursor $hwnd $x $y
    Start-Sleep -Milliseconds 140
    [ClipChromeSmoke]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    try {
        Start-Sleep -Milliseconds 35
        for ($step=1; $step -le 12; $step++) {
            Move-Cursor $hwnd ($x+[int]($dx*$step/12.0)) ($y+[int]($dy*$step/12.0))
            Start-Sleep -Milliseconds 16
        }
    } finally { [ClipChromeSmoke]::mouse_event(4,0,0,0,[UIntPtr]::Zero) }
    Start-Sleep -Milliseconds 240
    $after = Read-Chrome $hwnd
    if ([Math]::Abs($after.outer.x-$before.outer.x-$dx) -gt 8 -or
        [Math]::Abs($after.outer.y-$before.outer.y-$dy) -gt 8) { throw 'Caption did not follow the cursor without a jump' }
    $saved = Join-Path $env:BUFFER_TEST_DIR 'window-position'
    Wait-Until { (Test-Path $saved) -and (Get-Content $saved -Raw).Trim() -eq "$($after.outer.x) $($after.outer.y)" } 'Dragged position not saved'
    Save-EdgeFrame $after 'dragged'

    # Search still receives focus and editing; its first Escape clears but does not hide Clip.
    Click-Control $after ($after.client.x+[int](140*$scale)) ($after.client.y+[int](59*$scale))
    if ([ClipChromeSmoke]::GetForegroundWindow() -ne $hwnd) { throw 'Cannot type into Clip' }
    $shell.SendKeys('no-fixture-matches-this')
    Start-Sleep -Milliseconds 160
    Save-EdgeFrame (Read-Chrome $hwnd) 'search'
    $shell.SendKeys('{ESC}')
    Start-Sleep -Milliseconds 160
    if (![ClipChromeSmoke]::IsWindowVisible($hwnd)) { throw 'Search did not keep its input' }

    # More stays a regular clickable control, never part of the window caption.
    Click-Control $after ($after.client.x+$after.client.width-[int](62*$scale)) ($after.client.y+[int](22*$scale))
    Save-EdgeFrame (Read-Chrome $hwnd) 'menu'
    $shell.SendKeys('{ESC}')
    Start-Sleep -Milliseconds 160
    if (![ClipChromeSmoke]::IsWindowVisible($hwnd)) { throw 'More did not open a menu' }
    $stable = Read-Chrome $hwnd
    if ($stable.outer.x -ne $after.outer.x -or $stable.outer.y -ne $after.outer.y) { throw 'Client controls moved Clip' }

    Click-Control $after ($after.client.x+$after.client.width-[int](26*$scale)) ($after.client.y+[int](22*$scale))
    Wait-Until { ![ClipChromeSmoke]::IsWindowVisible($hwnd) } 'Close button not handled'
    if ($p.HasExited) { throw 'Close quit Clip rather than dismissing the panel' }
    $p.Kill()
    $p.WaitForExit()
    $p2 = Start-Preview
    $reopened = Read-Chrome $p2.MainWindowHandle
    Save-EdgeFrame $reopened 'reopened'
    if ($reopened.outer.x -ne $after.outer.x -or $reopened.outer.y -ne $after.outer.y) { throw 'Reopened Clip did not restore its position' }
    @{before=$before;after=$after;reopened=$reopened} | ConvertTo-Json -Depth 6 |
        Set-Content -Encoding utf8NoBOM (Join-Path $out "$Theme-geometry.json")
    if ($RequireClientFit -and $reopened.clipInterceptsOutsideClient -contains $true) {
        throw 'Clip intercepts a point outside the client surface'
    }
    if ($RequireClientFit -and @($reopened.footerBottomColors | Select-Object -Unique).Count -ne 1) {
        throw 'Footer color changes before the lower client edge'
    }
    Write-Host "Caption drag, search, menu, dismiss and reopen passed at $($reopened.dpi) DPI ($Theme)."
} finally {
    foreach ($process in @($p,$p2)) {
        if ($process -and !$process.HasExited) { $process.Kill(); $process.WaitForExit() }
    }
    $env:LOCALAPPDATA = $oldProfile
    $env:BUFFER_TEST_DIR = $oldTest
    if ($previousDpi -ne [IntPtr]::Zero) { [void][ClipChromeSmoke]::SetThreadDpiAwarenessContext($previousDpi) }
}
