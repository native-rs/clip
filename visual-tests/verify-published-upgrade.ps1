[CmdletBinding()]
param([string]$OutputDirectory = 'upgrade-evidence')
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_WORKFLOW -cne 'Clip') {
    throw 'Uses disposable Windows desktop and synthetic clipboard and must run only on the Clip workflow on a GitHub-hosted Windows runner'
}
if ($env:BUFFER_TEST_DIR) { throw 'Fixture must use the real installed app profile, not a test override' }
$versionOld = $env:CLIP_UPGRADE_FROM
if ($versionOld -notin '0.9.5','0.9.6','0.9.7','0.9.8','0.9.9','0.9.10') { throw 'Unknown published upgrade baseline' }
$versionNew = (Get-Content 'checks/version.txt' -Raw).Trim()
if ($versionNew -notmatch '^\d+\.\d+\.\d+$' -or [version]$versionNew -le [version]$versionOld) { throw 'Expected a version newer than the public compatibility fixture' }
$arpRoot = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$clipProfile = Join-Path $env:LOCALAPPDATA 'Buffer'
$history = Join-Path $clipProfile 'history.dat'
$keepWindowsWinV = Join-Path $clipProfile 'keep-system-win-v'
$marker = Join-Path $env:LOCALAPPDATA 'native/components/native.clip.path'
$root = (New-Item -ItemType Directory -Force $OutputDirectory).FullName
$download = (New-Item -ItemType Directory -Force (Join-Path $env:RUNNER_TEMP 'clip-published-097')).FullName
$specs = @(
    [pscustomobject]@{
        Id='inno'; OtherArp='native.Clip.Preview_is1'; Arp='Buffer.Clipboard_is1'; folder='Programs\Buffer';
        Old='Clip-Setup-0.9.8.exe'; OldSha='78d8b1f68431a9184ff02235c4c9de33764d74cd6301634f577f5ef7fc23b810';
        New="dist/Clip-Setup-$versionNew.exe"; NewSha=(Get-Content 'checks/inno.sha256' -Raw).Trim(); Uninstall='unins000.exe'; Flags=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NORESTARTAPPLICATIONS')
    },
    [pscustomobject]@{
        Id='native-preview'; OtherArp='Buffer.Clipboard_is1'; Arp='native.Clip.Preview_is1'; folder='Programs\native\Clip Preview';
        Old='Clip-Preview-Setup-0.9.8-x64.exe'; OldSha='278f65fef4d8cad35528f3f36bb880b2e1aa5dec1d237813582628ebaefef40a';
        New="dist/packages/Clip-Preview-Setup-$versionNew-x64.exe"; NewSha=(Get-Content 'checks/preview.sha256' -Raw).Trim(); Uninstall='Uninstall.exe'; Flags=@('/silent')
    }
)
if ($versionOld -eq '0.9.9') {
    foreach ($s in $specs) {$s.Old=$s.Old.Replace('0.9.8','0.9.9')}
    $specs[0].OldSha='e647eeda0889e64f675ffea333acb5f3df40c8d17901d8b66e041e6233e90be4'
    $specs[1].OldSha='c20117c8e910a037913f87cccf65cae86dce2ebce2962dc21abb96fe7a1b2ce2'
}
if ($versionOld -eq '0.9.10') {
    foreach ($s in $specs) {$s.Old=$s.Old.Replace('0.9.8',$versionOld)}
    $specs[0].OldSha='ee8d9ae18d7469bc00a0ff35aca93348a3bbcfc8e52dad7a8f0277a5cf08ffa9'
    $specs[1].OldSha='6b5907614214c48703419ef323d35b69eed9b9fa6f063e785ba6ab597524dd73'
}
if ($versionOld -eq '0.9.7') {
    foreach ($s in $specs) {
        $s.Old=$s.Old.Replace('0.9.8','0.9.7')
        $s.OldSha=if($s.Id -eq 'inno') {'c7c05d7abf6138c220a786d67822069cd65d3b3eefcd95efa800e920252a4a61'} else {'b133ce508b1912244e7c0c69625ae7b4a63dbfefe08697d6e4f962b5f9885da0'}
    }
}
if ($versionOld -in '0.9.5','0.9.6') {
    foreach ($s in $specs) {
        $s.Old=$s.Old.Replace('0.9.8',$versionOld)
    }
    $specs[0].OldSha=if($versionOld -eq '0.9.5'){'7ba2386e423d87ffb7c4f827a4489baf58e3b141708491ecc19009ec3352ad2c'}else{'b149b398846db45548c35bad6ebc50449b1885074c9fb9355c56be52f446c913'}
    $specs[1].OldSha=if($versionOld -eq '0.9.5'){'7b6c78158c5c044599c8d2354bc894caa5385ec43ce174ef910d0411e1f98db5'}else{'eac417a787880c97787fdded926568e066dec445ae34b78d0eb82d7e3b1827e2'}
}
$specs=@($specs | Where-Object { $_.Id -ceq $env:CLIP_REPLAY_LANE })
if ($specs.Count -ne 1) { throw 'Explicit isolated lane required' }
function Set-GeneratedText([string]$text) {
    # Only for the two synthetic setup records before testing the candidate's hotkeys.
    # Retry a transient host clipboard lock, not the action under test.
    $lastError=$null
    for ($i=0; $i -lt 6; $i++) {
      try {
        [Windows.Forms.Clipboard]::SetText($text)
        if ([Windows.Forms.Clipboard]::GetText() -ceq $text) { return }
        $lastError='generated record not read back'
      } catch {
        $base=$_.Exception.GetBaseException()
        if (!($base -is [Runtime.InteropServices.ExternalException])) { throw }
        $lastError=$base.Message
      }
      Start-Sleep -Milliseconds 180
    }
    throw "Synthetic fixture clipboard unavailable before the candidate upgrade: $lastError"
}
function Has-ClipStartup {
    $run = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run')
    if (!$run) { return $false }
    try { return $null -ne $run.GetValue('Buffer',$null) } finally { $run.Dispose() }
}
foreach ($s in $specs) {
    $old = Join-Path $download $s.Old
    $url = "https://github.com/native-rs/clip/releases/download/v$versionOld/$($s.Old)"
    Invoke-WebRequest $url -OutFile $old
    if ((Get-FileHash $old -Algorithm SHA256).Hash -ne $s.OldSha) { throw "Wrong public $($s.Id) $versionOld installer digest" }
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
function Wait-RecalledText([uint32]$Before,[string]$Expected,[string]$Original) {
    # Observe only the two disposable test labels; never emit clipboard contents.
    # A sequence notification alone does not mean all formats are readable yet.
    $trace=[ordered]@{ matched=$false; sequenceChanged=$false; reads=0; lockedReads=0; unchangedReads=0; emptyReads=0; otherReads=0; stableFinalSequence=$null }
    $trace.matched=Wait-For {
        $current=[ClipUpgradeQa]::GetClipboardSequenceNumber()
        if ($current -eq $Before) { return $false }
        $trace.sequenceChanged=$true; $trace.reads++
        try { $value=[Windows.Forms.Clipboard]::GetText() }
        catch {
            if (!($_.Exception.GetBaseException() -is [Runtime.InteropServices.ExternalException])) { throw }
            $trace.lockedReads++; return $false
        }
        if ([ClipUpgradeQa]::GetClipboardSequenceNumber() -ne $current) { return $false }
        $trace.stableFinalSequence=$current
        if ($value -ceq $Expected) { return $true }
        if ($value -ceq $Original) { $trace.unchangedReads++ }
        elseif ([string]::IsNullOrEmpty($value)) { $trace.emptyReads++ }
        else { $trace.otherReads++ }
        return $false
    }
    return $trace
}
function Test-OldHistoryBaseline($App,[string]$Exe,[string]$Older,[string]$Newer) {
    # Prove the original A existed in the previously published app, not just
    # that an encrypted file happened to exist or its randomized hash changed.
    $open=Open-WithSecondLaunch $App $Exe
    if (!$open.matched) { throw 'Published old Clip did not foreground under its own PID for the baseline' }
    if ([Windows.Forms.Clipboard]::GetText() -cne $Newer) { throw 'Newer synthetic text B was not present before the old-app baseline' }
    $wnd=[ClipUpgradeQa]::GetForegroundWindow()
    if ([ClipUpgradeQa]::Owner($wnd) -ne $App.Id) { throw 'Old Clip lost focus before the baseline' }
    [void](Send-Physical $wnd 0x46 @(0xA2))
    if ([ClipUpgradeQa]::GetForegroundWindow() -ne $wnd) { throw 'Old Clip lost focus before typing baseline' }
    $events=[ClipUpgradeQa]::Ascii($Older)
    if ($events -ne 2*$Older.Length) { throw 'Incomplete baseline search input delivery' }
    Start-Sleep -Milliseconds 650
    $before=[ClipUpgradeQa]::GetClipboardSequenceNumber()
    [void](Send-Physical $wnd 0x0D)
    $observed=Wait-RecalledText $before $Older $Newer
    return $observed
}
function Probe-Hotkeys($App,[string]$Exe) {
    if (!(Clip-Hidden $App)) { throw 'Compare the same --background start state for 0.9.8 and 0.9.6' }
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
    $desktopInput | ConvertTo-Json -Depth 9 | Set-Content -Encoding utf8NoBOM (Join-Path $root 'desktop-preflight.json')
    foreach ($spec in $specs) {
        $report=[ordered]@{
            family=$spec.Id; status='failed'; oldSetupSha256=$spec.OldSha;
            candidateSetupSha256=(Get-FileHash $spec.New -Algorithm SHA256).Hash; arp=$spec.Arp;
            sourceRevision=(git rev-parse HEAD); osVersion=[Environment]::OSVersion.Version.ToString()
        }
        $oldApp=$null; $newApp=$null; $ownedProfile=$false
        $dir=Join-Path $env:LOCALAPPDATA $spec.folder
        $installed=Join-Path $dir 'Buffer.exe'
        $uninstaller=Join-Path $dir $spec.Uninstall
        try {
            if ((Test-Path -LiteralPath $dir) -or (Test-Path -LiteralPath (Join-Path $arpRoot $spec.Arp))) { throw 'Installation directory or ARP key already exists' }
            $ownedProfile=$true
            New-Item -ItemType Directory -Force $clipProfile | Out-Null
            New-Item -ItemType File -Path $keepWindowsWinV | Out-Null
            $prefHash=(Get-FileHash $keepWindowsWinV -Algorithm SHA256).Hash
            $labelA = if ($spec.Id -eq 'inno') { 'clipqainnopreservedhistoryalpha' } else { 'clipqanativepreservedhistoryalpha' }
            $labelB = if ($spec.Id -eq 'inno') { 'clipqainnonewerclipboardbeta' } else { 'clipqanativenewerclipboardbeta' }
            # Set generated contents before any Clip process may read the clipboard.
            Set-GeneratedText $labelA
            $flags = @($spec.Flags)
            if ($spec.Id -eq 'inno') { $flags += ('/DIR="' + $dir + '"') }
            Complete-Setup (Start-Setup $spec.OldPath $flags) "$($spec.Id) public $versionOld install"
            $arpBefore=Assert-Arp $spec $versionOld $installed
            $report.oldArpVersion=$arpBefore.DisplayVersion
            $report.oldPeVersion=(Get-Item $installed).VersionInfo.FileVersion
            $oldApp=Installed-Process $installed
            if (!$oldApp) { $oldApp=Start-Process $installed -ArgumentList '--background' -PassThru }
            if (@($oldApp).Count -ne 1) { throw 'Multiple unexpected Clip background processes' }
            Wait-Until { Test-Path -LiteralPath $history } "$versionOld did not save generated text"
            $oldHash=(Get-FileHash $history -Algorithm SHA256).Hash
            Set-GeneratedText $labelB
            Wait-Until { (Get-FileHash $history -Algorithm SHA256).Hash -ne $oldHash } "$versionOld did not persist the second generated record"
            $historyHash=(Get-FileHash $history -Algorithm SHA256).Hash
            $signature=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($history),0,8)
            if ($signature -ne 'BUFFER01') { throw 'Not the real encrypted history store' }
            $report.baseline=Probe-Hotkeys $oldApp $installed
            $oldApp=Ensure-Background $oldApp $installed
            if ($versionOld -in '0.9.8','0.9.9','0.9.10') {
                $report.publishedOldHistoryBaseline=Test-OldHistoryBaseline $oldApp $installed $labelA $labelB
                if (!$report.publishedOldHistoryBaseline.matched) { throw 'Already unable to recall generated A on the previously published old app before upgrade' }
                # Restore B via normal clipboard notification while old Clip is still listening.
                Set-GeneratedText $labelB
                Wait-Until { (Get-FileHash $history -Algorithm SHA256).Hash -ne $historyHash } 'Old Clip did not persist B after its UI baseline'
                $historyHash=(Get-FileHash $history -Algorithm SHA256).Hash
                $oldApp=Ensure-Background $oldApp $installed
            }
            $oldPid=$oldApp.Id
            if ($spec.Id -eq 'inno') {
                # Same flags as the in-app updater, with explicit graceful shutdown of the old PID.
                $flags += @('/BUFFERUPDATE=1','/MERGETASKS=!startup',"/BUFFERPID=$oldPid")
                $installer = Start-Setup (Resolve-Path -LiteralPath $spec.New).Path $flags
                Start-Sleep -Milliseconds 450
                Complete-Setup (Start-Setup $installed @('--exit')) 'Clip cooperative exit request'
                Wait-Until { $oldApp.HasExited } "$versionOld did not exit gracefully for Inno"
            } else {
                $installer = Start-Setup (Resolve-Path -LiteralPath $spec.New).Path $flags
            }
            Complete-Setup $installer "$($spec.Id) $versionOld to $versionNew upgrade"
            Wait-Until { $oldApp.HasExited } 'Old Clip process never exited during upgrade'
            $arpAfter=Assert-Arp $spec $versionNew $installed
            if ($arpAfter.UninstallString -ne $arpBefore.UninstallString) { throw 'In-place ARP uninstall target changed' }
            $report.newArpVersion=$arpAfter.DisplayVersion; $report.sameArpTarget=$true
            $version=(Get-Item $installed).VersionInfo
            if ($version.FileVersion -ne $versionNew -or $version.ProductVersion -ne $versionNew) { throw 'Candidate PE does not match the candidate version' }
            $report.newFileVersion=$version.FileVersion; $report.newProductVersion=$version.ProductVersion
            if (!(Test-Path -LiteralPath $keepWindowsWinV) -or (Get-FileHash $keepWindowsWinV -Algorithm SHA256).Hash -ne $prefHash) { throw 'Keep system Win+V preference was lost or changed' }
            if (Has-ClipStartup) { throw 'Upgrade silently opted in to startup' }
            $report.settingsFileUnchanged=$true; $report.startupRemainsOff=$true
            if (!(Test-Path -LiteralPath $history)) { throw 'Encrypted history was deleted' }
            $report.rawStoreDidNotChange=(Get-FileHash $history -Algorithm SHA256).Hash -eq $historyHash
            Wait-Until { $null -ne (Installed-Process $installed) } 'New release did not restart from its original install location'
            $newApp=Installed-Process $installed
            if (@($newApp).Count -ne 1 -or $newApp.Id -eq $oldPid) { throw 'Unexpected replacement process' }
            $report.restarted=$true
            Start-Sleep -Milliseconds 700
            $report.restart=Snapshot $newApp.Id 'after-upgrade-installer-restart'
            $report.restartWasBackground=Clip-Hidden $newApp
            if (!$report.restartWasBackground) {
                if ($spec.Id -eq 'inno') { $report.innoRestartWasUnexpectedlyVisible=$true }
                $report.installerRestartEscape=Test-Escape $newApp
            }
            $newApp=Ensure-Background $newApp $installed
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
                $report.historyClipboardRead=Wait-RecalledText $seq $labelA $labelB
                $report.preservedOldRecordCopied=$report.historyClipboardRead.matched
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
            Complete-Setup (Start-Setup $uninstaller $spec.Flags) "$($spec.Id) $versionNew uninstall"
            if ((Test-Path $installed) -or (Test-Path (Join-Path $arpRoot $spec.Arp))) { throw 'Installer did not remove its program and own ARP key' }
            if (!(Test-Path -LiteralPath $history) -or !(Test-Path -LiteralPath $keepWindowsWinV)) { throw 'Uninstall removed generated user settings or history' }
            $report.userRecordsSurvivedUninstall=$true
            $report.hubMarkerRemovedByUninstall=!(Test-Path -LiteralPath $marker)
            $report.status = 'complete-pass'
            if (!$desktopInput.registeredIndependentHotkey -or !$desktopInput.independentHotkeyReceived -or !$desktopInput.fixtureEscapeReceived) { $report.status='desktop-input-preflight-inconclusive' }
            if (!$report.baseline.hotkeyFocused -or !$report.baseline.escape.effect -or !$report.candidate.hotkeyFocused -or !$report.candidate.escape.effect) {
                $report.status = if ($report.hotkeyRegressed -or $report.escapeRegressed) { 'compared-regression' } else { 'not-fully-verified' }
            }
            if ($report.installerRestartEscape -and !$report.installerRestartEscape.effect) { $report.status='installer-restart-escape-not-verified' }
            if (!$report.hubMarkerRemovedByUninstall -or !$report.preservedOldRecordCopied -or !$report.keptSystemWinV -or $report.innoRestartWasUnexpectedlyVisible) { $report.status='functional-proof-incomplete' }
            if ($report.status -ne 'complete-pass') { $failures.Add("$($spec.Id): $($report.status)") }
            Write-Host "$($spec.Id): $($report.status); fallback baseline=$($report.baseline.hotkeyFocused) / candidate=$($report.candidate.hotkeyFocused); Esc baseline=$($report.baseline.escape.effect) / candidate=$($report.candidate.escape.effect); independent old-record recall=$($report.preservedOldRecordCopied)."
        } catch {
            $report.error=$_.Exception.Message
            $failures.Add("$($spec.Id): $($_.Exception.Message)")
            Write-Warning $report.error
        } finally {
            $report | ConvertTo-Json -Depth 13 | Set-Content -Encoding utf8NoBOM (Join-Path $root "$($spec.Id).json")
            foreach ($proc in @($oldApp,$newApp)) {
                if ($proc -and !$proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
            }
            if ($ownedProfile -and (Test-Path -LiteralPath $uninstaller)) {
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
