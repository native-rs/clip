[CmdletBinding()]
param([string]$OutputDirectory = 'upgrade-evidence')
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REF -ne 'refs/heads/qa/clip-inno-isolated-ab-62') {
    throw 'Uses disposable Windows desktop and synthetic clipboard and must run only on the exact GitHub-hosted QA branch'
}
if ($env:BUFFER_TEST_DIR) { throw 'Fixture must use the real installed app profile, not a test override' }
$versionOld = '0.9.5'
$versionNew = '0.9.6'
$build = Get-Content package-evidence/inno-build.json -Raw | ConvertFrom-Json
$arpRoot = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$clipProfile = Join-Path $env:LOCALAPPDATA 'Buffer'
$history = Join-Path $clipProfile 'history.dat'
$keepWindowsWinV = Join-Path $clipProfile 'keep-system-win-v'
$marker = Join-Path $env:LOCALAPPDATA 'native/components/native.clip.path'
$root = (New-Item -ItemType Directory -Force $OutputDirectory).FullName
$download = (New-Item -ItemType Directory -Force (Join-Path $env:RUNNER_TEMP 'clip-published-095')).FullName
$specs = @(
    [pscustomobject]@{
        Id='control-sw-hide'; OtherArp='native.Clip.Preview_is1'; Arp='Buffer.Clipboard_is1'; folder='Programs\Buffer';
        Old='Clip-Setup-0.9.5.exe'; OldSha='7ba2386e423d87ffb7c4f827a4489baf58e3b141708491ecc19009ec3352ad2c';
        New='replay-artifacts/Clip-Setup-0.9.6.exe'; NewSha='b4ceb15c4d1b6a27bdceb8e18d4ee1df4ac46fc734c1e6777040f38eb6353fa7'; Uninstall='unins000.exe'; Flags=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NORESTARTAPPLICATIONS')
    },
    [pscustomobject]@{
        Id='candidate-sw-shownormal'; OtherArp='native.Clip.Preview_is1'; Arp='Buffer.Clipboard_is1'; folder='Programs\Buffer';
        Old='Clip-Setup-0.9.5.exe'; OldSha='7ba2386e423d87ffb7c4f827a4489baf58e3b141708491ecc19009ec3352ad2c';
        New='dist/Clip-Setup-0.9.6.exe'; NewSha=$build.patchedSetupSha256; Uninstall='unins000.exe'; Flags=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NORESTARTAPPLICATIONS')
    }
)

$specs = @($specs | Where-Object { $_.Id -ceq $env:CLIP_REPLAY_LANE })
if ($specs.Count -ne 1) { throw 'Expected exactly one explicitly selected QA lane' }
function Has-ClipStartup {
    $run = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run')
    if (!$run) { return $false }
    try { return $null -ne $run.GetValue('Buffer',$null) } finally { $run.Dispose() }
}
foreach ($s in $specs) {
    $old = Join-Path $download $s.Old
    $url = "https://github.com/native-rs/clip/releases/download/v$versionOld/$($s.Old)"
    if (!(Test-Path -LiteralPath $old)) { Invoke-WebRequest $url -OutFile $old }
    if ((Get-FileHash $old -Algorithm SHA256).Hash -ne $s.OldSha) { throw "Wrong public $($s.Id) 0.9.5 installer digest" }
    $s | Add-Member -NotePropertyName OldPath -NotePropertyValue $old
    if (!(Test-Path -LiteralPath $s.New) -or (Get-FileHash $s.New -Algorithm SHA256).Hash -ne $s.NewSha) { throw "Candidate artifact missing or not byte-identical to the standard build: $($s.New)" }
}
if ((Test-Path -LiteralPath $clipProfile) -or (Has-ClipStartup) -or (Get-Process Buffer -ErrorAction SilentlyContinue)) {
    throw 'The profile is not pristine; refusing to touch existing Clip state'
}
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
public static class ClipUpgradeQa {
    [StructLayout(LayoutKind.Sequential)] public struct Point {public int x,y;}
    [StructLayout(LayoutKind.Sequential)] public struct Rect {public int left,top,right,bottom;}
    [StructLayout(LayoutKind.Sequential)] public struct Msg { public IntPtr hwnd; public uint id; public UIntPtr wParam; public IntPtr lParam; public uint time; public Point pt; public uint reserved; }
    [StructLayout(LayoutKind.Sequential)] private struct KeyInput { public ushort vk,scan; public uint flags,time; public UIntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] private struct MouseInput { public int x,y; public uint data,flags,time; public UIntPtr extra; }
    [StructLayout(LayoutKind.Explicit)] private struct DeviceInput { [FieldOffset(0)] public KeyInput key; [FieldOffset(0)] public MouseInput mouse; }
    [StructLayout(LayoutKind.Sequential)] private struct Input { public uint kind; public DeviceInput device; }
    public struct WindowEvidence { public long Hwnd; public uint Pid; public string Class; public bool Visible; public int Width,Height; }
    private delegate bool EnumCallback(IntPtr hwnd,IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumCallback callback,IntPtr zero);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr hwnd,StringBuilder name,int count);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd,out Rect box);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll",SetLastError=true)] public static extern bool RegisterHotKey(IntPtr hwnd,int identifier,uint mods,uint vk);
    [DllImport("user32.dll",SetLastError=true)] public static extern bool UnregisterHotKey(IntPtr hwnd,int identifier);
    [DllImport("user32.dll")] public static extern bool PeekMessage(out Msg msg,IntPtr hwnd,uint min,uint max,uint flags);
    [DllImport("user32.dll",SetLastError=true)] private static extern uint SendInput(uint count,Input[] input,int size);
    public static int InputSize() { return Marshal.SizeOf(typeof(Input)); }
    public static uint Owner(IntPtr hwnd) { uint pid; GetWindowThreadProcessId(hwnd,out pid); return pid; }
    public static WindowEvidence Describe(IntPtr hwnd) {
        var name=new StringBuilder(100); if(hwnd!=IntPtr.Zero) GetClassName(hwnd,name,name.Capacity);
        Rect b=new Rect(); if(hwnd!=IntPtr.Zero) GetWindowRect(hwnd,out b);
        return new WindowEvidence{Hwnd=hwnd.ToInt64(),Pid=Owner(hwnd),Class=name.ToString(),Visible=hwnd!=IntPtr.Zero&&IsWindowVisible(hwnd),Width=b.right-b.left,Height=b.bottom-b.top};
    }
    public static WindowEvidence[] Windows(uint pid) {
        var result=new List<WindowEvidence>();
        EnumWindows((hwnd,_)=>{if(Owner(hwnd)==pid)result.Add(Describe(hwnd));return true;},IntPtr.Zero);
        return result.ToArray();
    }
    private static Input Key(int code,bool up) { return new Input{ kind=1,device=new DeviceInput{key=new KeyInput{vk=(ushort)code,flags=up?2U:0U}}}; }
    private static uint Emit(Input[] inputs) {
        uint sent=SendInput((uint)inputs.Length,inputs,InputSize());
        if (sent!=inputs.Length) throw new Win32Exception(Marshal.GetLastWin32Error(),"SendInput did not accept the complete sequence");
        return sent;
    }
    public static uint Chord(int key,int[] modifiers) {
        var seq=new List<Input>(); foreach(int mod in modifiers)seq.Add(Key(mod,false));
        seq.Add(Key(key,false));seq.Add(Key(key,true));
        for(int i=modifiers.Length-1;i>=0;i--)seq.Add(Key(modifiers[i],true));
        return Emit(seq.ToArray());
    }
    public static uint Ascii(string text) {
        var seq=new List<Input>();
        foreach(char c in text) {
            if(c<'a'||c>'z')throw new ArgumentException("Expected alphabetic synthetic fixture text");
            int key=char.ToUpperInvariant(c);seq.Add(Key(key,false));seq.Add(Key(key,true));
        }
        return Emit(seq.ToArray());
    }

    public struct LaunchEvent { public uint Event,Pid,Tick; public long Hwnd; public bool VisibleAtDelivery; }
    private delegate void EventCallback(IntPtr hook,uint eventCode,IntPtr hwnd,int objectId,int childId,uint eventThread,uint tick);
    private static readonly EventCallback callback=OnEvent;
    private static readonly List<LaunchEvent> events=new List<LaunchEvent>();
    private static IntPtr foregroundHook,showHook;
    [DllImport("user32.dll",SetLastError=true)] private static extern IntPtr SetWinEventHook(uint first,uint last,IntPtr module,EventCallback fn,uint pid,uint thread,uint flags);
    [DllImport("user32.dll")] private static extern bool UnhookWinEvent(IntPtr hook);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd,uint kind);
    private static void OnEvent(IntPtr hook,uint eventCode,IntPtr hwnd,int objectId,int childId,uint eventThread,uint tick) {
        if(hwnd==IntPtr.Zero || objectId!=0 || childId!=0 || GetAncestor(hwnd,2U)!=hwnd)return;
        uint p=Owner(hwnd); if(p==0)return;
        events.Add(new LaunchEvent{ Event=eventCode,Pid=p,Tick=tick,Hwnd=hwnd.ToInt64(),VisibleAtDelivery=IsWindowVisible(hwnd) });
    }
    public static void BeginLaunchWatch() {
        events.Clear();
        foregroundHook=SetWinEventHook(3U,3U,IntPtr.Zero,callback,0,0,0);
        showHook=SetWinEventHook(0x8002U,0x8003U,IntPtr.Zero,callback,0,0,0);
        if(foregroundHook==IntPtr.Zero||showHook==IntPtr.Zero){EndLaunchWatch();throw new Win32Exception(Marshal.GetLastWin32Error(),"WinEvent watch unavailable");}
    }
    public static LaunchEvent[] EventsFor(uint pid) { return events.FindAll(e=>e.Pid==pid).ToArray(); }
    public static LaunchEvent[] EventsForWindow(IntPtr hwnd) { long h=hwnd.ToInt64();return events.FindAll(e=>e.Hwnd==h).ToArray(); }
    public static void EndLaunchWatch() {
        if(foregroundHook!=IntPtr.Zero)UnhookWinEvent(foregroundHook);
        if(showHook!=IntPtr.Zero)UnhookWinEvent(showHook);
        foregroundHook=IntPtr.Zero;showHook=IntPtr.Zero;
    }
}
'@
function Wait-Until([scriptblock]$Body,[string]$Message,[int]$TimeoutMs=10000) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        if (& $Body) { return }
        Start-Sleep -Milliseconds 100
    } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
    throw $Message
}
function Wait-For([scriptblock]$Body,[int]$TimeoutMs=4200) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        if (& $Body) { return $true }
        Start-Sleep -Milliseconds 75
    } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
    return $false
}
function Send-Physical([IntPtr]$Owner,[int]$Key,[int[]]$Mods=@()) {
    if ([ClipUpgradeQa]::GetForegroundWindow() -ne $Owner) { throw 'Refusing keyboard input to a different HWND' }
    return [int][ClipUpgradeQa]::Chord($Key,$Mods)
}
function Show-Fixture {
    $backdrop.Activate()
    [void][ClipUpgradeQa]::SetForegroundWindow($backdrop.Handle)
    Wait-Until { [ClipUpgradeQa]::GetForegroundWindow() -eq $backdrop.Handle } 'Unable to focus local fixture'
}
function Snapshot([uint32]$PidValue,[string]$Phase) {
    $foreground = [ClipUpgradeQa]::Describe([ClipUpgradeQa]::GetForegroundWindow())
    $owned = @([ClipUpgradeQa]::Windows($PidValue))
    return [ordered]@{
        phase=$Phase; atUtc=[DateTime]::UtcNow.ToString('o'); targetPid=$PidValue; foreground=$foreground;
        ownedWindows=$owned; hasOwnedVisible=@($owned | Where-Object Visible).Count -gt 0;
        ownedForeground=$foreground.Pid -eq $PidValue -and $foreground.Visible;
    }
}
function Clip-Hidden($App) {
    $App.Refresh()
    return !$App.HasExited -and !(@([ClipUpgradeQa]::Windows($App.Id) | Where-Object Visible).Count)
}
function Enter-ExactAppForeground($App) {
    $h=[ClipUpgradeQa]::GetForegroundWindow()
    if ([ClipUpgradeQa]::Owner($h) -eq $App.Id -and [ClipUpgradeQa]::IsWindowVisible($h)) { return $h }
    $panel = @( [ClipUpgradeQa]::Windows($App.Id) | Where-Object { $_.Visible -and $_.Width -gt 200 -and $_.Height -gt 200 } )[0]
    if (!$panel -or !$panel.Hwnd) { return [IntPtr]::Zero }
    Show-Fixture
    $h=[IntPtr]([Int64]$panel.Hwnd)
    [void][ClipUpgradeQa]::SetForegroundWindow($h)
    if (!(Wait-For { [ClipUpgradeQa]::GetForegroundWindow() -eq $h })) { return [IntPtr]::Zero }
    return $h
}
function Open-WithSecondLaunch($App,[string]$Exe) {
    if (!(Clip-Hidden $App)) { throw 'Double-launch proof must begin with the exact app already running and its panel hidden' }
    Show-Fixture
    $before=Snapshot $App.Id 'before-second-exe-launch'
    $second=Start-Setup $Exe @()
    Complete-Setup $second 'Second Clip launch to its existing process'
    $matched=Wait-For { [ClipUpgradeQa]::Owner([ClipUpgradeQa]::GetForegroundWindow()) -eq $App.Id -and !(Clip-Hidden $App) }
    $after=Snapshot $App.Id 'after-second-exe-launch'
    return [ordered]@{matched=$matched;before=$before;after=$after;secondPid=$second.Id}
}
function Test-Escape($App) {
    $h=Enter-ExactAppForeground $App
    $before=Snapshot $App.Id 'before-Escape'
    if ($h -eq [IntPtr]::Zero) {
        return [ordered]@{testable=$false;effect=$false;before=$before;after=$before;inputEvents=0}
    }
    $n=Send-Physical $h 0x1B
    $effect=Wait-For { (Clip-Hidden $App) -and ![ClipUpgradeQa]::IsWindowVisible($h) }
    return [ordered]@{testable=$true;effect=$effect;before=$before;after=(Snapshot $App.Id 'after-Escape');inputEvents=$n}
}
function Probe-Hotkeys($App,[string]$Exe) {
    if (!(Clip-Hidden $App)) { throw 'Compare the same --background start state for 0.9.5 and 0.9.6' }
    Show-Fixture
    $probe=[ordered]@{beforeFallback=(Snapshot $App.Id 'before-Ctrl-Alt-V')}
    $probe.fallbackEvents=Send-Physical $backdrop.Handle 0x56 @(0xA2,0xA4) # VK_LCONTROL/VK_LMENU
    $probe.hotkeyFocused=Wait-For { [ClipUpgradeQa]::Owner([ClipUpgradeQa]::GetForegroundWindow()) -eq $App.Id -and !(Clip-Hidden $App) }
    $probe.afterFallback=Snapshot $App.Id 'after-Ctrl-Alt-V'
    if ($probe.hotkeyFocused -or $probe.afterFallback.hasOwnedVisible) {
        $probe.escapeOpeningMethod='actual-hotkey'
    } else {
        $probe.escapeOpeningMethod='double-launch-for-isolated-Escape-only'
        $probe.escapeLaunchControl=Open-WithSecondLaunch $App $Exe
    }
    $probe.escape=Test-Escape $App
    return $probe
}
function Ensure-Background($App,[string]$Exe) {
    if (Clip-Hidden $App) { return $App }
    Complete-Setup (Start-Setup $Exe @('--exit')) 'Stop Clip to return to the background fixture precondition'
    Wait-Until { $App.HasExited } 'Could not stop the exact fixture Clip'
    $next=Start-Process $Exe -ArgumentList '--background' -PassThru
    Wait-Until { (Clip-Hidden $next) -and @([ClipUpgradeQa]::Windows($next.Id)).Count -gt 0 } 'Could not relaunch the same Clip in the background'
    Start-Sleep -Milliseconds 300
    return $next
}
function Desktop-Preflight {
    Show-Fixture
    if ([ClipUpgradeQa]::InputSize() -ne 40) { throw 'Host x64 Win32 INPUT layout mismatch' }
    $pre=[ordered]@{inputSize=[ClipUpgradeQa]::InputSize();foreground=(Snapshot $PID 'preflight')}
    $id=0x5E22
    $pre.registeredIndependentHotkey=[ClipUpgradeQa]::RegisterHotKey([IntPtr]::Zero,$id,0x4003,0x56)
    $pre.independentHotkeyReceived=$false; $pre.independentHotkeyEvents=0
    if ($pre.registeredIndependentHotkey) {
        try {
            $pre.independentHotkeyEvents=Send-Physical $backdrop.Handle 0x56 @(0xA2,0xA4)
            $msg=New-Object ClipUpgradeQa+Msg
            $sw=[Diagnostics.Stopwatch]::StartNew()
            do {
                if ([ClipUpgradeQa]::PeekMessage([ref]$msg,[IntPtr]::Zero,0x0312,0x0312,1) -and $msg.wParam.ToUInt64() -eq $id -and (($msg.lParam.ToInt64() -band 0xFFFF) -eq 3) -and (($msg.lParam.ToInt64() -shr 16) -eq 0x56)) {
                    $pre.independentHotkeyReceived=$true; break
                }
                Start-Sleep -Milliseconds 30
            } while ($sw.ElapsedMilliseconds -lt 2400)
        } finally { [void][ClipUpgradeQa]::UnregisterHotKey([IntPtr]::Zero,$id) }
    }
    [Windows.Forms.Application]::DoEvents()
    Show-Fixture
    $pre.escapeEvents=Send-Physical $backdrop.Handle 0x1B
    $msg=New-Object ClipUpgradeQa+Msg
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $pre.fixtureEscapeReceived=$false
    do {
        if ([ClipUpgradeQa]::PeekMessage([ref]$msg,$backdrop.Handle,0x0100,0x0100,1) -and $msg.wParam.ToUInt64() -eq 0x1B) {
            $pre.fixtureEscapeReceived=$true; break
        }
        Start-Sleep -Milliseconds 30
    } while ($sw.ElapsedMilliseconds -lt 2400)
    [Windows.Forms.Application]::DoEvents()
    return $pre
}
function Complete-WatchedInstall($Installer,[string]$Description) {
    $sw=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        if ($Installer.HasExited) { break }
        Start-Sleep -Milliseconds 10
    } while ($sw.ElapsedMilliseconds -lt 120000)
    if (!$Installer.HasExited) { throw "$Description did not finish" }
    if ($Installer.ExitCode) { throw "$Description returned $($Installer.ExitCode)" }
    [Windows.Forms.Application]::DoEvents()
}
function Confirm-WinEventFixture {
    $popup=[Windows.Forms.Form]::new()
    $popup.StartPosition='Manual'
    $popup.Bounds=[Drawing.Rectangle]::new(240,150,360,240)
    [ClipUpgradeQa]::BeginLaunchWatch()
    try {
        $popup.Show()
        $popup.Activate()
        [void][ClipUpgradeQa]::SetForegroundWindow($popup.Handle)
        $ok=Wait-For { 
            $evt=@([ClipUpgradeQa]::EventsForWindow($popup.Handle)).Event
            ($evt -contains 3) -and ($evt -contains 0x8002)
        } 3800
        $events=@([ClipUpgradeQa]::EventsForWindow($popup.Handle))
        if (!$ok) { throw 'WinEvent monitor did not independently see a controlled top-level show and foreground event' }
        return $events
    } finally { [ClipUpgradeQa]::EndLaunchWatch(); $popup.Close(); $popup.Dispose() }
}
function Complete-LaneCleanup($App,[string]$Path) {
    if (!$App -or $App.HasExited) { return }
    Complete-Setup (Start-Setup $Path @('--exit')) 'Cooperative cleanup of QA-owned Clip'
    Wait-Until { $App.HasExited } 'QA-owned Clip did not stop gracefully'
}
function Installed-Process([string]$Exe) {
    foreach ($candidate in (Get-CimInstance Win32_Process -Filter "Name='Buffer.exe'")) {
        if ($candidate.ExecutablePath -eq $Exe) { Get-Process -Id $candidate.ProcessId -ErrorAction SilentlyContinue }
    }
}
function Start-Setup([string]$Name,[string[]]$Flags) {
    $p = if ($Flags.Count -gt 0) { Start-Process -FilePath $Name -ArgumentList $Flags -PassThru } else { Start-Process -FilePath $Name -PassThru }
    $null = $p.Handle
    return $p
}
function Complete-Setup($P,[string]$Description) {
    if (!$P.WaitForExit(120000)) { throw "$Description did not finish" }
    if ($P.ExitCode) { throw "$Description exited $($P.ExitCode)" }
}
function Assert-Arp($Spec,[string]$Ver,[string]$ExePath) {
    $key=Join-Path $arpRoot $Spec.Arp
    if (!(Test-Path $key) -or (Test-Path (Join-Path $arpRoot $Spec.OtherArp))) { throw "$($Spec.Id) wrong or duplicate ARP key" }
    $receipt=Get-ItemProperty $key
    if ($receipt.DisplayVersion -ne $Ver -or $receipt.UninstallString -notmatch [regex]::Escape($Spec.Uninstall)) {
        throw "$($Spec.Id) incorrect ARP receipt: $($receipt.DisplayVersion)"
    }
    if (!(Test-Path -LiteralPath $ExePath) -or !(Test-Path -LiteralPath $marker) -or (Get-Content $marker -Raw).Trim() -ne $ExePath) {
        throw "$($Spec.Id) installed executable/Hub marker do not agree"
    }
    return $receipt
}
$backdrop = [Windows.Forms.Form]::new()
$backdrop.StartPosition = 'Manual'
$backdrop.Bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$backdrop.FormBorderStyle = 'None'
$backdrop.ShowInTaskbar = $false
$backdrop.BackColor = [Drawing.Color]::FromArgb(26,185,210)
$backdrop.Show()
$failures = [Collections.Generic.List[string]]::new()
try {
    $desktopInput = Desktop-Preflight
    if (!$desktopInput.registeredIndependentHotkey -or !$desktopInput.independentHotkeyReceived -or !$desktopInput.fixtureEscapeReceived) { throw 'Independent native keyboard preflight failed' }
    $desktopInput.monitorIndependentControl = Confirm-WinEventFixture
    $desktopInput | ConvertTo-Json -Depth 9 | Set-Content -Encoding utf8NoBOM (Join-Path $root 'desktop-preflight.json')
    foreach ($spec in $specs) {
        $report=[ordered]@{
            family=$spec.Id; status='failed'; oldSetupSha256=$spec.OldSha;
            candidateSetupSha256=(Get-FileHash $spec.New -Algorithm SHA256).Hash; arp=$spec.Arp;
            sourceRevision=(git rev-parse HEAD); osVersion=[Environment]::OSVersion.Version.ToString()
        }
        $oldApp=$null; $newApp=$null; $ownedProfile=$false; $didUninstall=$false; $watching=$false
        $dir=Join-Path $env:LOCALAPPDATA $spec.folder
        $installed=Join-Path $dir 'Buffer.exe'
        $uninstaller=Join-Path $dir $spec.Uninstall
        try {
            if ((Test-Path -LiteralPath $dir) -or (Test-Path -LiteralPath (Join-Path $arpRoot $spec.Arp))) { throw 'Installation directory or ARP key already exists' }
            $ownedProfile=$true
            New-Item -ItemType Directory -Force $clipProfile | Out-Null
            New-Item -ItemType File -Path $keepWindowsWinV | Out-Null
            $prefHash=(Get-FileHash $keepWindowsWinV -Algorithm SHA256).Hash
            $labelA = if ($spec.Id -eq 'control-sw-hide') { 'clipqaunpatchedpreservedhistoryalpha' } else { 'clipqapatchedpreservedhistoryalpha' }
            $labelB = if ($spec.Id -eq 'control-sw-hide') { 'clipqaunpatchednewerclipboardbeta' } else { 'clipqapatchednewerclipboardbeta' }
            # Set generated contents before any Clip process may read the clipboard.
            [Windows.Forms.Clipboard]::SetText($labelA)
            $flags = @($spec.Flags)
            $flags += ('/DIR="' + $dir + '"')
            Complete-Setup (Start-Setup $spec.OldPath $flags) "$($spec.Id) public 0.9.5 install"
            $arpBefore=Assert-Arp $spec $versionOld $installed
            $report.oldArpVersion=$arpBefore.DisplayVersion
            $report.oldPeVersion=(Get-Item $installed).VersionInfo.FileVersion
            $oldApp=Installed-Process $installed
            if (!$oldApp) { $oldApp=Start-Process $installed -ArgumentList '--background' -PassThru }
            if (@($oldApp).Count -ne 1) { throw 'Multiple unexpected Clip background processes' }
            Wait-Until { Test-Path -LiteralPath $history } '0.9.5 did not save generated text'
            $oldHash=(Get-FileHash $history -Algorithm SHA256).Hash
            [Windows.Forms.Clipboard]::SetText($labelB)
            Wait-Until { (Get-FileHash $history -Algorithm SHA256).Hash -ne $oldHash } '0.9.5 did not persist the second generated record'
            $historyHash=(Get-FileHash $history -Algorithm SHA256).Hash
            $signature=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($history),0,8)
            if ($signature -ne 'BUFFER01') { throw 'Not the real encrypted history store' }
            $report.baseline=Probe-Hotkeys $oldApp $installed
            $oldApp=Ensure-Background $oldApp $installed
            $oldPid=$oldApp.Id
            # Product Inno PID/dir/task flags and cooperative shutdown; no process termination.
            $flags += @('/BUFFERUPDATE=1','/MERGETASKS=!startup',"/BUFFERPID=$oldPid")
            Show-Fixture
            [ClipUpgradeQa]::BeginLaunchWatch()
            $watching=$true
            $report.restartWatchStartedUtc=[DateTime]::UtcNow.ToString('o')
            $installer=Start-Setup (Resolve-Path -LiteralPath $spec.New).Path $flags
            Start-Sleep -Milliseconds 350
            Complete-Setup (Start-Setup $installed @('--exit')) 'Clip cooperative exit request'
            Wait-Until { $oldApp.HasExited } '0.9.5 did not exit gracefully for Inno'
            Complete-WatchedInstall $installer "$($spec.Id) 0.9.5 to 0.9.6 upgrade"
            $arpAfter=Assert-Arp $spec $versionNew $installed
            if ($arpAfter.UninstallString -ne $arpBefore.UninstallString) { throw 'In-place ARP uninstall target changed' }
            $report.newArpVersion=$arpAfter.DisplayVersion; $report.sameArpTarget=$true
            $version=(Get-Item $installed).VersionInfo
            if ($version.FileVersion -ne $versionNew -or $version.ProductVersion -ne $versionNew) { throw 'Candidate PE version is not 0.9.6' }
            $report.newFileVersion=$version.FileVersion; $report.newProductVersion=$version.ProductVersion
            $report.installedPayloadSha256=(Get-FileHash $installed -Algorithm SHA256).Hash
            if ($report.installedPayloadSha256 -ne $build.identicalPayloadSha256) { throw 'The A/B cases must run byte-identical Clip executables from the standard package' }
            if (!(Test-Path -LiteralPath $keepWindowsWinV) -or (Get-FileHash $keepWindowsWinV -Algorithm SHA256).Hash -ne $prefHash) { throw 'Keep system Win+V preference was lost or changed' }
            if (Has-ClipStartup) { throw 'Upgrade silently opted in to startup' }
            $report.settingsFileUnchanged=$true; $report.startupRemainsOff=$true
            if (!(Test-Path -LiteralPath $history)) { throw 'Encrypted history was deleted' }
            $report.rawStoreDidNotChange=(Get-FileHash $history -Algorithm SHA256).Hash -eq $historyHash
            Wait-Until { $null -ne (Installed-Process $installed) } 'New release did not restart from its original install location'
            $newApp=Installed-Process $installed
            if (@($newApp).Count -ne 1 -or $newApp.Id -eq $oldPid) { throw 'Unexpected replacement process' }
            $report.restarted=$true
            Wait-Until { @([ClipUpgradeQa]::Windows($newApp.Id)).Count -gt 0 } 'Updated Clip did not create its own top-level HWND'
            $started=[Diagnostics.Stopwatch]::StartNew()
            $samples=0; $foundVisible=$false; $foundForeground=$false
            do {
                [Windows.Forms.Application]::DoEvents()
                $samples+=1
                $foundVisible=$foundVisible -or !(Clip-Hidden $newApp)
                $foundForeground=$foundForeground -or [ClipUpgradeQa]::Owner([ClipUpgradeQa]::GetForegroundWindow()) -eq $newApp.Id
                Start-Sleep -Milliseconds 12
            } while ($started.ElapsedMilliseconds -lt 1000)
            [Windows.Forms.Application]::DoEvents()
            $restoreEvents=@([ClipUpgradeQa]::EventsFor($newApp.Id))
            [ClipUpgradeQa]::EndLaunchWatch()
            $watching=$false
            $report.restart=Snapshot $newApp.Id 'after-upgrade-before-first-input'
            $report.restartWasBackground=Clip-Hidden $newApp
            $report.beforeFirstChordWatch=[ordered]@{
                samples=$samples; sampledMilliseconds=$started.ElapsedMilliseconds; visibleSample=$foundVisible; foregroundSample=$foundForeground;
                topLevelShowEvents=@($restoreEvents | Where-Object Event -eq 0x8002);
                foregroundEvents=@($restoreEvents | Where-Object Event -eq 3);
                allAppWinEvents=$restoreEvents
            }
            $report.noVisibleOrFocusFlash=$report.restartWasBackground -and !$foundVisible -and !$foundForeground -and !$report.beforeFirstChordWatch.topLevelShowEvents.Count -and !$report.beforeFirstChordWatch.foregroundEvents.Count
            if (!$report.restartWasBackground) { throw 'Automatic restart made Clip visible before the first chord' }
            $report.candidate=Probe-Hotkeys $newApp $installed
            $report.hotkeyRegressed=($report.baseline.hotkeyFocused -and !$report.candidate.hotkeyFocused)
            $report.escapeRegressed=($report.baseline.escape.testable -and $report.baseline.escape.effect -and (!$report.candidate.escape.testable -or !$report.candidate.escape.effect))
            $newApp=Ensure-Background $newApp $installed
            # This is an independent production route for proving history, never evidence for a hotkey.
            $report.historyControl=Open-WithSecondLaunch $newApp $installed
            $report.preservedOldRecordCopied=$false
            if (!$report.historyControl.matched) {
                $report.historyControlError='Second Buffer.exe launch did not foreground the existing upgraded process'
            } elseif ([Windows.Forms.Clipboard]::GetText() -cne $labelB) {
                $report.historyControlError='Precondition failed: clipboard no longer held generated B before searching older A'
            } else {
                $historyHwnd=[ClipUpgradeQa]::GetForegroundWindow()
                if ([ClipUpgradeQa]::Owner($historyHwnd) -ne $newApp.Id) { throw 'Refusing search keyboard input to another process' }
                [void](Send-Physical $historyHwnd 0x46 @(0xA2))  # Ctrl+F explicitly focuses the search.
                if ([ClipUpgradeQa]::GetForegroundWindow() -ne $historyHwnd) { throw 'Clip lost foreground before synthetic search text' }
                $report.historySearchEvents=[ClipUpgradeQa]::Ascii($labelA)
                Start-Sleep -Milliseconds 650
                $seq=[ClipUpgradeQa]::GetClipboardSequenceNumber()
                [void](Send-Physical $historyHwnd 0x0D)
                if (Wait-For { [ClipUpgradeQa]::GetClipboardSequenceNumber() -ne $seq }) {
                    $report.preservedOldRecordCopied=[Windows.Forms.Clipboard]::GetText() -ceq $labelA
                }
                $report.historyAfterEnter=Snapshot $newApp.Id 'after-history-copy-Enter'
                if (!$report.preservedOldRecordCopied) { $report.historyControlError='Did not copy generated older A after searching on upgraded Clip' }
            }
            # Observe Win+V after keyboard/history checks, so any real Windows overlay cannot interfere.
            $newApp=Ensure-Background $newApp $installed
            Show-Fixture
            $report.systemWinVBefore=Snapshot $newApp.Id 'before-system-Win-V'
            $report.systemWinVEvents=Send-Physical $backdrop.Handle 0x56 @(0x5B)
            Start-Sleep -Milliseconds 450
            $report.systemWinVAfter=Snapshot $newApp.Id 'after-system-Win-V'
            $report.keptSystemWinV=Clip-Hidden $newApp
            # Cooperative stop before uninstall keeps uninstall behavior separate from installer-driven restart.
            Complete-Setup (Start-Setup $installed @('--exit')) 'Stop Clip before uninstall'
            Wait-Until { $newApp.HasExited } 'New Clip did not stop'
            Complete-Setup (Start-Setup $uninstaller $spec.Flags) "$($spec.Id) 0.9.6 uninstall"
            if ((Test-Path $installed) -or (Test-Path (Join-Path $arpRoot $spec.Arp))) { throw 'Installer did not remove its program and own ARP key' }
            if (!(Test-Path -LiteralPath $history) -or !(Test-Path -LiteralPath $keepWindowsWinV)) { throw 'Uninstall removed generated user settings or history' }
            $didUninstall=$true
            $report.userRecordsSurvivedUninstall=$true
            $report.hubMarkerRemovedByUninstall=!(Test-Path -LiteralPath $marker)
            $report.firstHotkeyExpected=($spec.Id -eq 'candidate-sw-shownormal')
            $report.status = 'pass'
            if (!$report.baseline.hotkeyFocused -or !$report.baseline.escape.effect -or !$report.candidate.escape.effect -or !$report.noVisibleOrFocusFlash -or !$report.rawStoreDidNotChange -or !$report.preservedOldRecordCopied -or !$report.keptSystemWinV -or ($report.candidate.hotkeyFocused -ne $report.firstHotkeyExpected)) { $report.status='ab-proof-incomplete' }
            if ($spec.Id -eq 'control-sw-hide' -and ($report.candidate.afterFallback.hasOwnedVisible -or $report.candidate.afterFallback.foreground.Pid -ne $newApp.Id)) { $report.status='control-did-not-reproduce-hidden-foreground' }
            if ($report.status -ne 'pass') { $failures.Add("$($spec.Id): $($report.status)") }
            Write-Host "$($spec.Id): $($report.status); startup stayed hidden/no focus flash=$($report.noVisibleOrFocusFlash); 0.9.5 hotkey=$($report.baseline.hotkeyFocused); first 0.9.6 hotkey=$($report.candidate.hotkeyFocused); Esc=$($report.candidate.escape.effect); independent old-record recall=$($report.preservedOldRecordCopied)."
        } catch {
            $report.error=$_.Exception.Message
            $failures.Add("$($spec.Id): $($_.Exception.Message)")
            Write-Warning $report.error
        } finally {
            $report | ConvertTo-Json -Depth 13 | Set-Content -Encoding utf8NoBOM (Join-Path $root "$($spec.Id).json")
            if ($watching) { [ClipUpgradeQa]::EndLaunchWatch() }
            foreach ($proc in @($oldApp,$newApp)) {
                if ($proc -and !$proc.HasExited) { 
                    try { Complete-LaneCleanup $proc $installed } catch { $failures.Add("$($spec.Id) cleanup: $($_.Exception.Message)") } 
                }
            }
            if (!$didUninstall -and $ownedProfile -and (Test-Path -LiteralPath $uninstaller)) {
                try { Complete-Setup (Start-Setup $uninstaller $spec.Flags) 'QA-owned cleanup uninstall' } catch { Write-Warning $_ }
            }
            if ($ownedProfile -and (Test-Path -LiteralPath $clipProfile)) {
                Move-Item -LiteralPath $clipProfile -Destination (Join-Path $download "$($spec.Id)-disposable-profile")
            }
        }
    }
} finally {
    [Windows.Forms.Clipboard]::Clear()
    $backdrop.Close(); $backdrop.Dispose()
}
if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
