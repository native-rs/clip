# Run on a disposable, interactive Windows desktop. Uses demo data, isolated settings
# and actual mouse input; does not launch the clipboard listener or modify the real profile.
[CmdletBinding()]
param(
    [string]$Executable = 'target/release/rust-clipboard.exe',
    [ValidateSet('light','dark')][string]$Theme = 'light',
    [string]$OutputDirectory = 'target/clip-window-check',
    [switch]$RequireClientFit,
    [switch]$InstalledResident
)
$ErrorActionPreference = 'Stop'
if ($InstalledResident -and ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:RUNNER_OS -ne 'Windows' -or (Get-Process Buffer -ErrorAction SilentlyContinue))) {
    throw 'Resident integration tests require a clean, disposable Windows runner'
}
$exe = (Resolve-Path -LiteralPath $Executable).Path
$out = (New-Item -ItemType Directory -Force $OutputDirectory).FullName
$testProfile = New-Item -ItemType Directory -Force (Join-Path $out "profile-$([Guid]::NewGuid())")
$oldProfile = $env:LOCALAPPDATA
$oldTest = $env:BUFFER_TEST_DIR

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
if (-not ('ClipChromeSmoke' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ClipChromeSmoke {
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int x,y; }
    [StructLayout(LayoutKind.Sequential)] public struct Box { public int left,top,right,bottom; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [StructLayout(LayoutKind.Sequential)] struct MonitorInfo { public uint Size;public Box Monitor,Work;public uint Flags; }
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr window,uint nearest);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern bool GetMonitorInfoW(IntPtr monitor,ref MonitorInfo info);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr window,IntPtr order,int x,int y,int w,int h,uint flags);
    public static Box MonitorBounds(IntPtr h,bool work) {
        var info=new MonitorInfo {Size=(uint)Marshal.SizeOf<MonitorInfo>()};
        if(!GetMonitorInfoW(MonitorFromWindow(h,2),ref info))throw new InvalidOperationException("Cannot read live monitor bounds");
        return work?info.Work:info.Monitor;
    }
    public static void CoverTestMonitor(IntPtr h) {
        uint p;GetWindowThreadProcessId(h,out p);if(p!=(uint)System.Diagnostics.Process.GetCurrentProcess().Id)throw new InvalidOperationException("Not our fixture");
        var monitor=MonitorBounds(h,false);Box actual;
        if(!SetWindowPos(h,new IntPtr(-1),monitor.left,monitor.top,monitor.right-monitor.left,monitor.bottom-monitor.top,0x10)
            || !GetWindowRect(h,out actual) || actual.left!=monitor.left || actual.top!=monitor.top || actual.right!=monitor.right || actual.bottom!=monitor.bottom)
            throw new InvalidOperationException("Fixture must cover the physical monitor before snapshot");
    }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Box box);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd,out Box box);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hwnd,ref Point point);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern int GetWindowRgnBox(IntPtr hwnd,out Box box);
    [DllImport("user32.dll")] public static extern IntPtr GetWindowLongPtrW(IntPtr hwnd,int index);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd,int attribute,out Box box,int size);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls,IntPtr title);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint x,uint y,uint data,UIntPtr extra);
    delegate bool EnumProc(IntPtr h,IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f,IntPtr p);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,System.Text.StringBuilder s,int n);
    public static string Describe(IntPtr h) {
        uint p;GetWindowThreadProcessId(h,out p);var s=new System.Text.StringBuilder(100);GetClassName(h,s,s.Capacity);
        string name="unknown";try{name=System.Diagnostics.Process.GetProcessById((int)p).ProcessName;}catch{}
        Box b;GetClientRect(h,out b);return String.Format("hwnd={0} pid={1} process={5} class={2} size={3}x{4}",h,p,s,b.right,b.bottom,name);
    }
    public static IntPtr VisiblePanel(int pid) {
        IntPtr found=IntPtr.Zero;int matches=0;
        EnumWindows((h,arg)=>{uint p;Box b;GetWindowThreadProcessId(h,out p);
            if(p==(uint)pid && IsWindowVisible(h) && GetClientRect(h,out b) && b.right>=180 && b.bottom>=220){found=h;matches++;}
            return true;},IntPtr.Zero);return matches==1?found:IntPtr.Zero;
    }
    public static bool Hits(IntPtr hwnd,int x,int y) { return WindowFromPoint(new Point {x=x,y=y}) == hwnd; }
}
'@
}

function Wait-Until([scriptblock]$condition,[string]$failure) {
    $deadline = (Get-Date).AddSeconds(10)
    do {
        if (& $condition) { return }
        Start-Sleep -Milliseconds 80
    } while ((Get-Date) -lt $deadline)
    throw $failure
}
function Read-Pixel([int]$x,[int]$y) {
    $image = New-Object System.Drawing.Bitmap 1,1
    $graphics = [System.Drawing.Graphics]::FromImage($image)
    try {
        $graphics.CopyFromScreen($x,$y,0,0,$image.Size)
        return $image.GetPixel(0,0)
    } finally { $graphics.Dispose(); $image.Dispose() }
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
    # Do not publish a screenshot of a foreign window behind the fixture.
    # These probes are outside even the old caption strips (not the edge probes).
    $sx = $outer.x + [int]($outer.width/2); $sy = $outer.y+[int]($outer.height/2)
    if (![ClipChromeSmoke]::Hits($backdrop.Handle,$outer.x-12,$sy) -or
        ![ClipChromeSmoke]::Hits($backdrop.Handle,$sx,$outer.y-12)) {
        $pt1=[ClipChromeSmoke+Point]::new();$pt1.x=$outer.x-12;$pt1.y=$sy
        $pt2=[ClipChromeSmoke+Point]::new();$pt2.x=$sx;$pt2.y=$outer.y-12
        $owner1=[ClipChromeSmoke]::Describe([ClipChromeSmoke]::WindowFromPoint($pt1))
        $owner2=[ClipChromeSmoke]::Describe([ClipChromeSmoke]::WindowFromPoint($pt2))
        $fixtureBox=[ClipChromeSmoke+Box]::new();[void][ClipChromeSmoke]::GetWindowRect($backdrop.Handle,[ref]$fixtureBox)
        throw "Test backdrop ($($fixtureBox.left),$($fixtureBox.top) to $($fixtureBox.right),$($fixtureBox.bottom)) is not exposed: left ($($pt1.x),$($pt1.y)) $owner1; top ($($pt2.x),$($pt2.y)) $owner2; no diagnostic frame recorded"
    }
    $pixel = New-Object System.Drawing.Bitmap 1,4
    $graphics = [System.Drawing.Graphics]::FromImage($pixel)
    try {
        $graphics.CopyFromScreen($client.x+[int]($client.width/2),$client.y+$client.height-5,0,0,$pixel.Size)
        $footerBottomColors = @(0..3 | ForEach-Object { '{0:x8}' -f $pixel.GetPixel(0,$_).ToArgb() })
    } finally { $graphics.Dispose(); $pixel.Dispose() }
    $l = $client.x
    $t = $client.y
    $r = $client.x + $client.width - 1
    $b = $client.y + $client.height - 1
    $cornerColor0 = Read-Pixel $l $t
    $cornerColor1 = Read-Pixel $r $t
    $cornerColor2 = Read-Pixel $l $b
    $cornerColor3 = Read-Pixel $r $b
    # Teal pixels may be dimmed by the OS shadow, but remain visibly tinted.
    $corners = @($cornerColor0,$cornerColor1,$cornerColor2,$cornerColor3) | ForEach-Object {
        [pscustomobject]@{ rgb = '{0:x8}' -f $_.ToArgb(); showsBackdrop = ($_.G -gt ($_.R+10) -and $_.B -gt ($_.R+15)) }
    }
    $cornerHit = @(
        [ClipChromeSmoke]::Hits($hwnd,$l,$t)
        [ClipChromeSmoke]::Hits($hwnd,$r,$t)
        [ClipChromeSmoke]::Hits($hwnd,$l,$b)
        [ClipChromeSmoke]::Hits($hwnd,$r,$b)
    )
    # Outside the left/right/bottom faces, not just the four corners. This
    # detects a second visible plate even when the HWND does not intercept it.
    $fringe = @(
        foreach ($d in @(1,4,8)) {
            foreach ($q in @(0.25,0.5,0.75)) {
                Read-Pixel ($l-$d) ($t+[int](($b-$t)*$q))
                Read-Pixel ($r+$d) ($t+[int](($b-$t)*$q))
                Read-Pixel ($l+[int](($r-$l)*$q)) ($b+$d)
            }
        }
    ) | ForEach-Object { [pscustomobject]@{rgb='{0:x8}' -f $_.ToArgb(); showsBackdrop=($_.G -gt ($_.R+10) -and $_.B -gt ($_.R+15))} }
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
        corners = $corners; fringe = $fringe
        clipInterceptsRoundedCorners = $cornerHit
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
# Inspect the actual selected GPUI filter, not an exported CSS or token report.
function Assert-TabInk($chrome,[bool]$teal) {
    $want=if($Theme -eq 'dark'){if($teal){'414F4E'}else{'53474E'}}else{if($teal){'BFCCCC'}else{'D1C4CC'}}
    $rgb=[Drawing.ColorTranslator]::FromHtml("#$want")
    $scale=$chrome.dpi/96.0
    $width=[int](140*$scale); $height=[int](84*$scale)
    Wait-Until {
        $bmp=New-Object Drawing.Bitmap($width,$height)
        $g=[Drawing.Graphics]::FromImage($bmp)
        try {
            $g.CopyFromScreen($chrome.client.x,($chrome.client.y+[int](55*$scale)),0,0,$bmp.Size)
            $hits=0
            for($y=0;$y -lt $height;$y+=2){
                for($x=0;$x -lt $width;$x+=2){
                    $at=$bmp.GetPixel($x,$y)
                    if([Math]::Abs($at.R-$rgb.R) -le 2 -and [Math]::Abs($at.G-$rgb.G) -le 2 -and [Math]::Abs($at.B-$rgb.B) -le 2){$hits++}
                }
            }
            return $hits -ge 28
        } finally {$g.Dispose();$bmp.Dispose()}
    } "Actual selected Clip filter did not paint #$want on $Theme"
}
function Start-Panel {
    if ($InstalledResident) {
        # Start hidden, then open the installed resident via its real second-instance
        # invocation. Do not send mouse input or copy content from an existing profile.
        $p = Start-Process $exe -ArgumentList '--background' -WindowStyle Hidden -PassThru
    } else {
        $p = Start-Process $exe -ArgumentList '--preview' -PassThru
    }
    try {
        if ($InstalledResident) {
            Wait-Until { [ClipChromeSmoke]::FindWindow('Buffer.Clipboard.Panel',[IntPtr]::Zero) -ne [IntPtr]::Zero } 'No resident controller'
            $open = Start-Process $exe -PassThru
            if (!$open.WaitForExit(8000)) {throw 'Second instance did not hand off to resident'}
        }
        Wait-Until {
            $p.Refresh()
            if ($p.HasExited) { throw "Clip exited ($($p.ExitCode))" }
            [ClipChromeSmoke]::VisiblePanel($p.Id) -ne [IntPtr]::Zero
        } 'Clip panel not visible'
        $script:measuredPanel=[ClipChromeSmoke]::VisiblePanel($p.Id)
        # Process.MainWindowHandle/AppActivate can select the emulated helper on
        # Win11 ARM. Verify the actual rendered, visible top-level window instead.
        if ([ClipChromeSmoke]::GetForegroundWindow() -ne $measuredPanel -and !$InstalledResident) { [void]$shell.AppActivate($p.Id) }
        try {Wait-Until { [ClipChromeSmoke]::GetForegroundWindow() -eq $measuredPanel } 'Foreground is not Clip'}
        catch {throw "Foreground is not resident: expected $([ClipChromeSmoke]::Describe($measuredPanel)), actual $([ClipChromeSmoke]::Describe([ClipChromeSmoke]::GetForegroundWindow()))"}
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
$backdrop = $null
try {
    $env:LOCALAPPDATA = $testProfile.FullName
    $env:BUFFER_TEST_DIR = Join-Path $testProfile.FullName 'clipboard'
    $core = New-Item -ItemType Directory -Force (Join-Path $testProfile.FullName 'native/core')
    @{schema=1;shared=@{theme=$Theme;notifications=$false};shortcuts=@{}} | ConvertTo-Json -Compress |
        Set-Content -Encoding utf8NoBOM (Join-Path $core 'settings.v1.json')
    $shell = New-Object -ComObject WScript.Shell
    # A static background belonging to the test process, not the runner's desktop apps.
    $backdrop = New-Object System.Windows.Forms.Form
    $backdrop.StartPosition = 'Manual'
    $backdrop.FormBorderStyle = 'None'
    $backdrop.ShowInTaskbar = $false
    # The resident is topmost. Keep the opaque fixture immediately below it;
    # otherwise the runner's console may legitimately be the visible desktop.
    $backdrop.TopMost = $true
    $backdrop.BackColor = [System.Drawing.Color]::FromArgb(26,185,210)
    $backdrop.Show()
    # Use live physical bounds: Windows Forms Screen can cache the old virtual
    # display size from before the hosted session changed resolution / DPI.
    [ClipChromeSmoke]::CoverTestMonitor($backdrop.Handle)
    [System.Windows.Forms.Application]::DoEvents()
    # Model a user launching Clip from an interactive desktop. A test console
    # or first-run overlay is not evidence that the actual panel got input.
    $backdrop.Activate()
    if ([ClipChromeSmoke]::GetForegroundWindow() -ne $backdrop.Handle) {
        $current=[ClipChromeSmoke]::Describe([ClipChromeSmoke]::GetForegroundWindow())
        if($current -match '(?i)process=(LockApp|LogonUI|consent|CredentialUIBroker|winlogon)\b') {
            throw "Hosted session is not an unlocked input desktop: $current"
        }
        $area=[ClipChromeSmoke]::MonitorBounds($backdrop.Handle,$false)
        $exposed=$null
        foreach($xy in @(@(0.75,0.5),@(0.25,0.5),@(0.9,0.9),@(0.1,0.1))){
            $xx=$area.left+[int](($area.right-$area.left)*$xy[0]);$yy=$area.top+[int](($area.bottom-$area.top)*$xy[1])
            if([ClipChromeSmoke]::Hits($backdrop.Handle,$xx,$yy)){$exposed=@($xx,$yy);break}
        }
        if(!$exposed){throw "Foreground fixture cannot receive input; current: $current"}
        $xx=$exposed[0];$yy=$exposed[1]
        if(![ClipChromeSmoke]::Hits($backdrop.Handle,$xx,$yy)){throw 'The fixture lost the point before activation'}
        [void][ClipChromeSmoke]::SetCursorPos($xx,$yy)
        [ClipChromeSmoke]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
        [ClipChromeSmoke]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
        [System.Windows.Forms.Application]::DoEvents()
        if([ClipChromeSmoke]::GetForegroundWindow() -ne $backdrop.Handle){throw "Cannot establish test desktop focus. Current: $([ClipChromeSmoke]::Describe([ClipChromeSmoke]::GetForegroundWindow()))"}
    }
    $p = Start-Panel
    $hwnd = $measuredPanel
    $before = Read-Chrome $hwnd
    $before | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8NoBOM (Join-Path $out "$Theme-before-geometry.json")
    Assert-TabInk $before $false
    $scale = $before.dpi / 96.0
    $x = $before.client.x + [int](180*$scale)
    $y = $before.client.y + [int](22*$scale)
    # At 150% 420x440 DIP can fill most of the runner's display height.
    # Stay on the same monitor so restoring a valid saved position is comparable.
    $work=[ClipChromeSmoke]::MonitorBounds($hwnd,$true)
    $dx = -[Math]::Min([int](112*$scale), [Math]::Max(0,$before.outer.x-$work.Left-16))
    $dy = -[Math]::Min([int](78*$scale), [Math]::Max(0,$before.outer.y-$work.Top-16))
    if ([Math]::Abs($dx)+[Math]::Abs($dy) -lt 24) {throw 'The test monitor has no room for the drag gesture'}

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
    # Same setting format as Hub. An unrelated component must not override Clip.
    @('accent.clip=teal','accent.flow=orange') | Set-Content -Encoding utf8NoBOM (Join-Path $core 'look.v1.txt')
    $p2 = Start-Panel
    $reopened = Read-Chrome $measuredPanel
    Assert-TabInk $reopened $true
    Save-EdgeFrame $reopened 'reopened'
    if ($reopened.outer.x -ne $after.outer.x -or $reopened.outer.y -ne $after.outer.y) { throw 'Reopened Clip did not restore its position' }
    @{before=$before;after=$after;reopened=$reopened} | ConvertTo-Json -Depth 6 |
        Set-Content -Encoding utf8NoBOM (Join-Path $out "$Theme-geometry.json")
    if ($RequireClientFit -and $reopened.clipInterceptsOutsideClient -contains $true) {
        throw 'Clip intercepts a point outside the client surface'
    }
    if ($RequireClientFit) {
        foreach ($sample in @($before,$after,$reopened)) {
            if (@($sample.fringe | Where-Object { !$_.showsBackdrop }).Count) {
                throw "A solid strip covers the desktop outside Clip at $($sample.dpi) DPI"
            }
            foreach ($k in @('x','y','width','height')) {
                if ($sample.outer.$k -ne $sample.client.$k) {
                    throw "Unpainted system frame at ${k}: client $($sample.client.$k), outer $($sample.outer.$k), dpi $($sample.dpi)"
                }
            }
        }
        if (@($reopened.corners | Where-Object { !$_.showsBackdrop }).Count) {
            throw 'The compositor fixture is obscured by an opaque corner'
        }
        if ($reopened.clipInterceptsRoundedCorners -contains $true) {
            throw 'Clip intercepts a point in a clipped corner'
        }
        $footer = if ($Theme -eq 'light') { 'fff3f3f3' } else { 'ff202020' }
        if (@($reopened.footerBottomColors | Where-Object { $_ -ne $footer }).Count) {
            throw "Footer pixels above lower client edge: $($reopened.footerBottomColors -join ','); wanted $footer"
        }
    }
    Write-Host "Caption drag, search, menu, dismiss and reopen passed at $($reopened.dpi) DPI ($Theme)."
} finally {
    foreach ($process in @($p,$p2)) {
        if ($process -and !$process.HasExited) { $process.Kill(); $process.WaitForExit() }
    }
    if ($backdrop) { $backdrop.Close(); $backdrop.Dispose() }
    $env:LOCALAPPDATA = $oldProfile
    $env:BUFFER_TEST_DIR = $oldTest
    if ($previousDpi -ne [IntPtr]::Zero) { [void][ClipChromeSmoke]::SetThreadDpiAwarenessContext($previousDpi) }
}
