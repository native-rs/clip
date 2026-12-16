[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Executable,
    [ValidateSet('light','dark')][string]$Theme,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REF -ne 'refs/heads/qa/clip-menu-win-gui-77e10cd') {
    throw 'This clipboard/keyboard QA may run only on its disposable GitHub-hosted desktop'
}
$exe = (Resolve-Path -LiteralPath $Executable).Path
$out = (Resolve-Path -LiteralPath $OutputDirectory).Path
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class ClipKeyboardQa {
    [StructLayout(LayoutKind.Sequential)] public struct Box { public int Left,Top,Right,Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X,Y; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd,out Box box);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hwnd,ref Point point);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern void keybd_event(byte key,byte scan,uint flags,UIntPtr extra);
    [DllImport("user32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    public static extern IntPtr CreateWindowEx(int ex,string cls,string text,uint style,int x,int y,int w,int h,IntPtr parent,IntPtr menu,IntPtr instance,IntPtr data);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)]
    public static extern int GetWindowText(IntPtr hwnd,StringBuilder buffer,int length);
    public static string Text(IntPtr hwnd) { var b = new StringBuilder(128); GetWindowText(hwnd,b,b.Capacity); return b.ToString(); }
    public static void Key(int key,bool up) { keybd_event((byte)key,0,up ? 2U : 0U,UIntPtr.Zero); }
}
'@
function Wait-Until([scriptblock]$Body,[string]$Message) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        if (& $Body) { return }
        Start-Sleep -Milliseconds 80
    } while ($timer.ElapsedMilliseconds -lt 10000)
    throw $Message
}
function Key([IntPtr]$Owner,[int]$VKey,[int]$Modifier=0) {
    if ([ClipKeyboardQa]::GetForegroundWindow() -ne $Owner) { throw 'Refusing to send keys to a non-fixture HWND' }
    try {
        if ($Modifier) { [ClipKeyboardQa]::Key($Modifier,$false); Start-Sleep -Milliseconds 40 }
        [ClipKeyboardQa]::Key($VKey,$false)
        Start-Sleep -Milliseconds 45
    } finally {
        [ClipKeyboardQa]::Key($VKey,$true)
        if ($Modifier) { [ClipKeyboardQa]::Key($Modifier,$true) }
    }
    Start-Sleep -Milliseconds 240
}
function Run-Length($Image,[int]$X1,[int]$X2,[int]$Y1,[int]$Y2,[int]$Shade,[switch]$Vertical) {
    $max = 0
    for ($y=$Y1; $y -lt $Y2; $y++) {
        $run = 0
        for ($x=$X1; $x -lt $X2; $x++) {
            $px = if ($Vertical) { $Image.GetPixel($y,$x) } else { $Image.GetPixel($x,$y) }
            if ([Math]::Abs($px.R-$Shade) -le 3 -and [Math]::Abs($px.G-$Shade) -le 3 -and [Math]::Abs($px.B-$Shade) -le 3) {
                ++$run
                if ($run -gt $max) { $max = $run }
            } else { $run = 0 }
        }
    }
    return $max
}
function Capture([string]$Step,[string]$Focus='') {
    $size = New-Object ClipKeyboardQa+Box
    $pt = New-Object ClipKeyboardQa+Point
    if (![ClipKeyboardQa]::GetClientRect($panel,[ref]$size) -or ![ClipKeyboardQa]::ClientToScreen($panel,[ref]$pt)) { throw 'Clip measurement failed' }
    $width = $size.Right; $height=$size.Bottom
    $scale = [ClipKeyboardQa]::GetDpiForWindow($panel) / 96.0
    if ($width -lt 320*$scale -or $height -lt 210*$scale) { throw "Unexpected Clip surface: $width x $height" }
    $im = [Drawing.Bitmap]::new($width,$height)
    $g = [Drawing.Graphics]::FromImage($im)
    try {
        $g.CopyFromScreen($pt.X,$pt.Y,0,0,$im.Size)
        $im.Save((Join-Path $out "$Theme-$Step.png"),[Drawing.Imaging.ImageFormat]::Png)
        $shade = if ($Theme -eq 'dark') { 200 } else { 61 } # Design tokens #C8C8C8/#3D3D3D
        $search = Run-Length $im ([int](26*$scale)) ([int](176*$scale)) ([int](44*$scale)) ([int](77*$scale)) $shade
        $more = Run-Length $im ($width-[int](77*$scale)) ($width-[int](46*$scale)) ([int](5*$scale)) ([int](40*$scale)) $shade
        # Require the full row-specific outline: a long horizontal edge with two
        # vertical menu edges. The search outline crosses menu0 in y, but its
        # vertical edges are far outside these menu-relative x bounds.
        $menu = @(0..4 | ForEach-Object {
            $i = $_
            $top = [int]((44+32*$i)*$scale)
            $bottom = [int]((76+32*$i)*$scale)
            $centerTop = [int]((52+32*$i)*$scale)
            $centerBottom = [int]((69+32*$i)*$scale)
            $horizontal = Run-Length $im ($width-[int](263*$scale)) ($width-[int](60*$scale)) $top $bottom $shade
            $left = Run-Length $im $centerTop $centerBottom ($width-[int](280*$scale)) ($width-[int](270*$scale)) $shade -Vertical
            $right = Run-Length $im $centerTop $centerBottom ($width-[int](55*$scale)) ($width-[int](45*$scale)) $shade -Vertical
            [pscustomobject]@{horizontal=$horizontal;left=$left;right=$right;row=$i}
        })
        $seen = [Collections.Generic.List[string]]::new()
        if ($search -ge 120*$scale) { $seen.Add('search') }
        if ($more -ge 15*$scale) { $seen.Add('more') }
        for ($i=0; $i -lt 5; $i++) {
            if ($menu[$i].horizontal -ge 175*$scale -and $menu[$i].left -ge 12*$scale -and $menu[$i].right -ge 12*$scale) { $seen.Add("menu$i") }
        }
        $historyRect = [Drawing.Rectangle]::new([int](24*$scale),[int](133*$scale),$width-[int](48*$scale),[int](99*$scale))
        $historyPane = $im.Clone($historyRect,[Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $encoded = [IO.MemoryStream]::new()
        try {
            $historyPane.Save($encoded,[Drawing.Imaging.ImageFormat]::Png)
            $paneHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($encoded.ToArray()))
        } finally { $encoded.Dispose(); $historyPane.Dispose() }
        $entry = [ordered]@{step=$Step; width=$width; height=$height; dpi=[ClipKeyboardQa]::GetDpiForWindow($panel); searchRun=$search; moreRun=$more; menuRuns=$menu; historyPaneSha256=$paneHash; focus=@($seen.ToArray()); expected=$Focus}
        $steps.Add($entry)
        if ($Focus -and ($seen.Count -ne 1 -or $seen[0] -ne $Focus)) { throw "$Step expected $Focus, saw $($seen -join ','); search $search, more $more, menu $menu" }
    } finally { $g.Dispose(); $im.Dispose() }
}
function Assert-NoCopy([string]$Step) {
    [Windows.Forms.Application]::DoEvents()
    if ([ClipKeyboardQa]::GetClipboardSequenceNumber() -ne $clipSequence) { throw "$Step modified the synthetic clipboard" }
    if ([ClipKeyboardQa]::Text($edit) -cne $unchangedEdit) { throw "$Step modified the external test Edit" }
    if ($app.HasExited -or ![ClipKeyboardQa]::IsWindowVisible($panel) -or [ClipKeyboardQa]::GetForegroundWindow() -ne $panel) { throw "$Step lost the Clip menu/foreground" }
}
$build = [Environment]::OSVersion.Version.ToString()
$testBase = Join-Path $env:RUNNER_TEMP ("clip-kbd-" + [Guid]::NewGuid().ToString('N'))
$env:LOCALAPPDATA = $testBase
$env:BUFFER_TEST_DIR = Join-Path $testBase 'history'
$profileDirectory = New-Item -ItemType Directory -Force (Join-Path $testBase 'native/core')
@{schema=1;shared=@{theme=$Theme;notifications=$false};shortcuts=@{}} | ConvertTo-Json -Compress |
    Set-Content -Encoding utf8NoBOM (Join-Path $profileDirectory.FullName 'settings.v1.json')
$steps = [Collections.Generic.List[object]]::new()
$oldDpi = [ClipKeyboardQa]::SetThreadDpiAwarenessContext([IntPtr](-4))
$app=$null; $backdrop=$null; $panel=[IntPtr]::Zero; $report=[ordered]@{theme=$Theme; osBuild=$build; entryPoint='background Clip + real LWin+V'; status='failed'; steps=$steps}
try {
    $unchangedEdit = 'CLIP_QA_EXTERNAL_EDIT_SENTINEL'
    $labelA = 'CLIP_QA_GENERATED_A_A4C3E2'
    $labelB = 'CLIP_QA_GENERATED_B_B5D4F3'
    $backdrop = [Windows.Forms.Form]::new()
    $backdrop.StartPosition = 'Manual'
    $backdrop.Bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $backdrop.FormBorderStyle = 'None'
    $backdrop.ShowInTaskbar = $false
    $backdrop.BackColor = [Drawing.Color]::FromArgb(26,185,210)
    $backdrop.Show()
    $edit = [ClipKeyboardQa]::CreateWindowEx(0,'Edit',$unchangedEdit,0x50810080,40,40,340,38,$backdrop.Handle,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero)
    if ($edit -eq [IntPtr]::Zero) { throw 'Could not create fixture native Edit' }
    # Never read the desktop clipboard before overwriting it with this generated text.
    [Windows.Forms.Clipboard]::SetText($labelA)
    $app = Start-Process $exe -ArgumentList '--background' -PassThru
    Start-Sleep -Milliseconds 2300
    if ($app.HasExited) { throw "Background Clip exited: $($app.ExitCode)" }
    $app.Refresh()
    if ($app.MainWindowHandle -ne [IntPtr]::Zero -and [ClipKeyboardQa]::IsWindowVisible($app.MainWindowHandle)) { throw 'Background Clip was already visible; Win+V would not prove the entry point' }
    [Windows.Forms.Clipboard]::SetText($labelB)
    $clipSequence = [ClipKeyboardQa]::GetClipboardSequenceNumber()
    Start-Sleep -Milliseconds 550
    $backdrop.Activate()
    [void][ClipKeyboardQa]::SetForegroundWindow($backdrop.Handle)
    [void][ClipKeyboardQa]::SetFocus($edit)
    [void][ClipKeyboardQa]::SetCursorPos(4,4)
    Wait-Until { [ClipKeyboardQa]::GetForegroundWindow() -eq $backdrop.Handle } 'Could not foreground the generated foreign Edit fixture'
    Key $backdrop.Handle 0x56 0x5B # V with Left Windows
    Wait-Until {
        $app.Refresh()
        if ($app.HasExited) { throw "Clip exited: $($app.ExitCode)" }
        $app.MainWindowHandle -ne [IntPtr]::Zero -and [ClipKeyboardQa]::IsWindowVisible($app.MainWindowHandle) -and [ClipKeyboardQa]::GetForegroundWindow() -eq $app.MainWindowHandle
    } 'Real Win+V did not foreground Clip'
    $panel = $app.MainWindowHandle
    $report.winVFocused = $true
    Start-Sleep -Milliseconds 450
    Capture '00-open'
    $ordinaryHistoryPane = $steps[-1].historyPaneSha256
    Key $panel 0x09  # Tab, search -> More
    Capture '01-tab-more' 'more'
    Key $panel 0x09 0x10 # Shift+Tab -> search
    Capture '02-shift-tab-search' 'search'
    Key $panel 0x09 0x10 # Shift+Tab -> More
    Capture '03-shift-tab-more' 'more'
    Key $panel 0x0D # Enter on the opener
    Capture '04-enter-open-first' 'menu0'
    Key $panel 0x28
    Capture '05-down-second' 'menu1'
    Key $panel 0x28
    Capture '06-down-third' 'menu2'
    Key $panel 0x26
    Capture '07-up-second' 'menu1'
    Key $panel 0x23 # End
    Capture '08-end-last' 'menu4'
    Key $panel 0x26
    Capture '09-up-fourth' 'menu3'
    Key $panel 0x24 # Home
    Capture '10-home-first' 'menu0'
    Key $panel 0x1B
    Capture '11-escape-more' 'more'
    Assert-NoCopy 'Escape'
    Key $panel 0x20 # Space opens the focused More button
    Capture '12-space-open-first' 'menu0'
    Key $panel 0x09 # Tab from popup returns to search
    Capture '13-popup-tab-search' 'search'
    Key $panel 0x09
    Capture '14-tab-more' 'more'
    Key $panel 0x28 # Down opens the menu
    Capture '15-down-open-first' 'menu0'
    Key $panel 0x28
    Capture '16-down-queue' 'menu1'
    Key $panel 0x0D # Queue action does not write the clipboard or insert into the external Edit
    Capture '17-enter-queue-action' 'more'
    Assert-NoCopy 'Enter on Queue'
    if ($steps[-1].historyPaneSha256 -eq $ordinaryHistoryPane) { throw 'Enter on Queue did not switch away from the generated history rows' }
    $report.enterAppliedQueue = $true
    Key $panel 0x26 # Up opens at the last item
    Capture '18-up-open-last' 'menu4'
    Key $panel 0x24
    Capture '19-home-first' 'menu0'
    Key $panel 0x20 # 'Only text' action
    Capture '20-space-text-action' 'more'
    Assert-NoCopy 'Space on Text'
    if ($steps[-1].historyPaneSha256 -ne $ordinaryHistoryPane) { throw 'Space on Text did not restore the generated text rows after Queue' }
    $report.spaceAppliedText = $true
    $report.menuActionsLeftClipboardAndExternalEditUnchanged = $true
    # Positive control: normal history Enter copies a generated item (not in popup).
    # If server process integrity excludes external paste, do not claim that path.
    Key $panel 0x09
    Capture '21-tab-search' 'search'
    Key $panel 0x28
    Key $panel 0x0D
    Wait-Until { [ClipKeyboardQa]::GetClipboardSequenceNumber() -ne $clipSequence } 'Positive control: no normal history copy from generated contents'
    $newClipboard = [Windows.Forms.Clipboard]::GetText()
    if ($newClipboard -cne $labelA -and $newClipboard -cne $labelB) { throw 'Positive control returned something other than the generated fixture' }
    $report.ordinaryHistoryCopyPositiveControl = $true
    $report.ordinaryPasteIntoNativeEditPositiveControl = [ClipKeyboardQa]::Text($edit).Contains($newClipboard)
    $report.status = 'pass'
    Write-Host "Win+V and Clip keyboard focus/actions passed ($Theme); normal history copy positive control; qualified external paste = $($report.ordinaryPasteIntoNativeEditPositiveControl)"
} catch {
    $report.error = $_.Exception.Message
    if ($panel -ne [IntPtr]::Zero -and [ClipKeyboardQa]::GetForegroundWindow() -eq $panel) {
        try { Capture 'failure' } catch {}
    }
    throw
} finally {
    $report | ConvertTo-Json -Depth 7 | Set-Content -Encoding utf8NoBOM (Join-Path $out "$Theme-keyboard.json")
    if ($app -and !$app.HasExited) { $app.Kill(); $app.WaitForExit() }
    [Windows.Forms.Clipboard]::Clear()
    if ($backdrop) { $backdrop.Close(); $backdrop.Dispose() }
    if ($oldDpi -ne [IntPtr]::Zero) { [void][ClipKeyboardQa]::SetThreadDpiAwarenessContext($oldDpi) }
}
