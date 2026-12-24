param([Parameter(Mandatory)][ValidateSet('inno','native-preview')][string]$Family,
      [Parameter(Mandatory)][string]$Probe,
      [ValidateSet('clean','upgrade-current','upgrade-previous','upgrade-099','upgrade-0910')][string]$Scenario='clean')
$ErrorActionPreference='Stop'
if($env:RUNNER_ENVIRONMENT -ne 'github-hosted'){throw 'Disposable Windows fixture only'}
$Probe=(Resolve-Path $Probe).Path
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class ClipConsentQa {
    [StructLayout(LayoutKind.Sequential)] public struct Point {public int x,y;}
    [StructLayout(LayoutKind.Sequential)] public struct Rect {public int l,t,r,b;}
    [StructLayout(LayoutKind.Sequential)] struct Event {public uint vk,scan,flags,time;public UIntPtr extra;}
    [StructLayout(LayoutKind.Sequential)] struct Key {public ushort vk,scan;public uint flags,time;public UIntPtr extra;}
    [StructLayout(LayoutKind.Sequential)] struct Mouse {public int x,y;public uint data,flags,time;public UIntPtr extra;}
    [StructLayout(LayoutKind.Explicit)] struct Device {[FieldOffset(0)]public Key key;[FieldOffset(0)]public Mouse mouse;}
    [StructLayout(LayoutKind.Sequential)] struct Input {public uint kind; public Device device;}
    delegate IntPtr Proc(int code,IntPtr wp,IntPtr lp);
    delegate bool EnumProc(IntPtr hwnd,IntPtr param);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc fn,IntPtr param);
    public static int WindowCount(uint pid) {
        int count=0;
        EnumWindows((hw,_)=>{if(Owner(hw)==pid) ++count;return true;},IntPtr.Zero);
        return count;
    }
    static readonly Proc CountTestV=Count;
    static IntPtr hook;
    const uint Tag=0x6E617469;
    public static int VDown,VUp;
    public static int PointerSettleMs=120; // only an unmodified historical installer needs hover to settle
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetWindowsHookEx(int type,Proc proc,IntPtr module,uint thread);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook,int code,IntPtr wp,IntPtr lp);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll",SetLastError=true)] static extern uint SendInput(uint count,Input[] inputs,int size);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd,int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr hwnd,ref Point point);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls,string title);
    public static IntPtr Controller() { return FindWindow("Buffer.Clipboard.Panel",null); }
    public static uint Owner(IntPtr hwnd) {uint pid; GetWindowThreadProcessId(hwnd,out pid); return pid;}
    public static void Begin() {
        hook=SetWindowsHookEx(13,CountTestV,GetModuleHandle(null),0);
        if(hook==IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
    }
    public static void End() {if(hook!=IntPtr.Zero) UnhookWindowsHookEx(hook);}
    static IntPtr Count(int code,IntPtr wp,IntPtr lp) {
        if(code==0) {
            var evt=Marshal.PtrToStructure<Event>(lp);
            if(evt.vk==0x56 && evt.extra.ToUInt64()==Tag) {
                if((evt.flags & 128)!=0) ++VUp; else ++VDown;
            }
        }
        // This observer never retains input and never consumes it.
        return CallNextHookEx(hook,code,wp,lp);
    }
    static void Emit(Input[] inputs) {
        if(Marshal.SizeOf<Input>()!=40 || SendInput((uint)inputs.Length,inputs,40)!=inputs.Length)
            throw new Win32Exception(Marshal.GetLastWin32Error());
    }
    static Input Keyboard(int code,bool up) {return new Input{kind=1,device=new Device{key=new Key{vk=(ushort)code,flags=up?2U:0U,extra=(UIntPtr)Tag}}};}
    public static void Chord(int key,int[] mods) {
        var items=new List<Input>();
        foreach(var m in mods) items.Add(Keyboard(m,false));
        items.Add(Keyboard(key,false));items.Add(Keyboard(key,true));
        for(int i=mods.Length-1;i>=0;--i) items.Add(Keyboard(mods[i],true));
        Emit(items.ToArray());
    }
    public static void HoverTitle(IntPtr hwnd) {
        double scale=GetDpiForWindow(hwnd)/96.0;
        var pt=new Point{x=(int)Math.Round(150*scale),y=(int)Math.Round(22*scale)};
        if(!ClientToScreen(hwnd,ref pt) || !SetCursorPos(pt.x,pt.y)) throw new Win32Exception();
        System.Threading.Thread.Sleep(150); // seed the old drag hover deliberately
    }
    public static void Click(IntPtr hwnd,int xFromRight,int y) {
        Rect rect; if(!GetClientRect(hwnd,out rect)) throw new Win32Exception();
        double scale=GetDpiForWindow(hwnd)/96.0; if(scale==0) throw new Win32Exception();
        var pt=new Point{x=rect.r-(int)Math.Round(scale*xFromRight),y=(int)Math.Round(scale*y)};
        if(!ClientToScreen(hwnd,ref pt) || !SetCursorPos(pt.x,pt.y)) throw new Win32Exception();
        // In Settings the pointer starts over the caption; let the window see it enter the client area first.
        if (PointerSettleMs > 0) System.Threading.Thread.Sleep(PointerSettleMs);
        Emit(new Input[]{new Input{kind=0,device=new Device{mouse=new Mouse{flags=2}}},new Input{kind=0,device=new Device{mouse=new Mouse{flags=4}}}});
    }
}
'@
function Await([scriptblock]$Condition,[string]$Description,[int]$Millis=8000) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        if (& $Condition) {return}
        Start-Sleep -Milliseconds 25
    } while($clock.ElapsedMilliseconds -lt $Millis)
    throw $Description
}
function Run-Setup([string]$Exe,[string[]]$CommandArgs) {
    $p=Start-Process $Exe -ArgumentList $CommandArgs -PassThru
    try {
        $null=$p.Handle
        if (!$p.WaitForExit(90000) -or $p.ExitCode) {throw "$Exe did not succeed: $($p.ExitCode)"}
    } finally { $p.Dispose() }
}
$profile=Join-Path $env:RUNNER_TEMP "Clip-live-binding-$Family"
$env:BUFFER_TEST_DIR=$profile
$choice=Join-Path $profile 'use-clip-win-v-v1'
$legacy=Join-Path $profile 'keep-system-win-v'
$componentMarkers=Join-Path $env:LOCALAPPDATA 'native/components'
$version=(Get-Content 'checks/version.txt' -Raw).Trim()
if ($Family -eq 'inno') {
    $setup=(Resolve-Path "dist/Clip-Setup-$version.exe").Path
    $sum=(Get-Content 'checks/inno.sha256' -Raw).Trim()
    $dir=Join-Path $env:LOCALAPPDATA 'Programs/Buffer'
    $setupArgs=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/MERGETASKS="!startup,!desktopicon"')
    $remove='unins000.exe'
    $oldAsset='Clip-Setup-0.9.8.exe'
    $oldHash='78d8b1f68431a9184ff02235c4c9de33764d74cd6301634f577f5ef7fc23b810'
    $arp='Buffer.Clipboard_is1'
} else {
    $setup=(Resolve-Path "dist/packages/Clip-Preview-Setup-$version-x64.exe").Path
    $sum=(Get-Content 'checks/preview.sha256' -Raw).Trim()
    $dir=Join-Path $env:LOCALAPPDATA 'Programs/native/Clip Preview'
    $setupArgs=@('/silent')
    $remove='Uninstall.exe'
    $oldAsset='Clip-Preview-Setup-0.9.8-x64.exe'
    $oldHash='278f65fef4d8cad35528f3f36bb880b2e1aa5dec1d237813582628ebaefef40a'
    $arp='native.Clip.Preview_is1'
}
$oldVersion=if ($Scenario -eq 'upgrade-previous') {'0.9.7'} else {'0.9.8'}
if ($oldVersion -eq '0.9.7') {
    $oldAsset=$oldAsset.Replace('0.9.8','0.9.7')
    $oldHash=if ($Family -eq 'inno') {'c7c05d7abf6138c220a786d67822069cd65d3b3eefcd95efa800e920252a4a61'} else {'b133ce508b1912244e7c0c69625ae7b4a63dbfefe08697d6e4f962b5f9885da0'}
}
if ($Scenario -eq 'upgrade-099') {
    $oldVersion='0.9.9'
    $oldAsset=$oldAsset.Replace('0.9.8',$oldVersion)
    $oldHash=if ($Family -eq 'inno') {'e647eeda0889e64f675ffea333acb5f3df40c8d17901d8b66e041e6233e90be4'} else {'c20117c8e910a037913f87cccf65cae86dce2ebce2962dc21abb96fe7a1b2ce2'}
}
if ($Scenario -eq 'upgrade-0910') {
    $oldVersion='0.9.10'
    $oldAsset=$oldAsset.Replace('0.9.8',$oldVersion)
    $oldHash=if ($Family -eq 'inno') {'ee8d9ae18d7469bc00a0ff35aca93348a3bbcfc8e52dad7a8f0277a5cf08ffa9'} else {'6b5907614214c48703419ef323d35b69eed9b9fa6f063e785ba6ab597524dd73'}
}
$exe=Join-Path $dir 'Buffer.exe'
if((Get-FileHash $setup -Algorithm SHA256).Hash -ine $sum){ throw 'Unexpected installer bytes' }
# Native Setup removes its uninstaller asynchronously and may leave an empty
# install directory. No previous program, owned uninstaller or ARP receipt may remain.
$arpPath=Join-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' $arp
if((Test-Path $profile) -or (Test-Path $exe) -or (Test-Path (Join-Path $dir $remove)) -or (Test-Path $arpPath)){
    throw 'Expected independent fixture with no Clip installation'
}
foreach($id in 'hub','shell','srez','path'){if(Test-Path (Join-Path $componentMarkers "native.$id.path")){throw "Not a standalone runner: $id"}}
# Compute the pointer and the resident HWND bounds in the same physical coordinate
# space, including after a per-monitor scale change in the hosted Win11 session.
$previousDpi=[ClipConsentQa]::SetThreadDpiAwarenessContext([IntPtr](-4))
$fixture=[Windows.Forms.Form]::new()
$fixture.Text='Clip synthetic test window'
$fixture.ShowInTaskbar=$false
$fixture.Show()
function Focus-Fixture {
    $fixture.Activate()
    [void][ClipConsentQa]::SetForegroundWindow($fixture.Handle)
    Await { [ClipConsentQa]::GetForegroundWindow() -eq $fixture.Handle } 'Could not focus synthetic input recipient'
}
function Open-Standalone {
    $script:App=Start-Process $exe -ArgumentList '--background' -PassThru
    Await { [ClipConsentQa]::Owner([ClipConsentQa]::Controller()) -eq $App.Id -and [ClipConsentQa]::WindowCount($App.Id) -ge 2 } "Installed Clip did not open hidden controller (PID=$($App.Id), exited=$($App.HasExited))"
    Start-Sleep -Milliseconds 650  # GPUI registers keys after creating the hidden controller
}
function Exit-Clip {
    Run-Setup $exe @('--exit')
    Await { $App.HasExited } 'Clip did not exit'
}
function Is-ClipForeground { [ClipConsentQa]::Owner([ClipConsentQa]::GetForegroundWindow()) -eq $App.Id }
function Probe-Key([int[]]$Mods,[bool]$ExpectClip,[bool]$ExpectPassed,[string]$Phase) {
    Focus-Fixture
    [ClipConsentQa]::VDown=0; [ClipConsentQa]::VUp=0
    [ClipConsentQa]::Chord(0x56,$Mods)
    if($ExpectClip){Await { Is-ClipForeground } "$Phase did not open the installed Clip (tagged V $([ClipConsentQa]::VDown)/$([ClipConsentQa]::VUp))"}
    if($ExpectPassed){Await { [ClipConsentQa]::VDown -eq 1 -and [ClipConsentQa]::VUp -eq 1 } "$Phase did not pass the chord to Windows hook chain"}
    Start-Sleep -Milliseconds 400
    [Windows.Forms.Application]::DoEvents()
    if((Is-ClipForeground) -ne $ExpectClip){throw "$Phase unexpected Clip focus"}
    if(!$ExpectPassed -and ([ClipConsentQa]::VDown -ne 0 -or [ClipConsentQa]::VUp -ne 0)){throw "$Phase leaked a handled shortcut"}
    Write-Host "PASS $Family $Phase Clip=$ExpectClip observer=$([ClipConsentQa]::VDown)/$([ClipConsentQa]::VUp)"
}
function Close-Panel {
    [ClipConsentQa]::Chord(0x1B,@())
    Start-Sleep -Milliseconds 100
    if(Is-ClipForeground){[ClipConsentQa]::Chord(0x1B,@())}
    Await { !(Is-ClipForeground) } 'Escape did not close the panel'
}
function Toggle-Setting([bool]$Enabled,[switch]$LegacyFormat,[switch]$AlreadyInSettings,[switch]$Predecessor) {
    # These use the actual More menu, Preferences, and GPUI toggle switch at current DPI.
    $hwnd=[ClipConsentQa]::GetForegroundWindow()
    if(!(Is-ClipForeground)){throw 'Expected actual panel focused before settings'}
    if(!$AlreadyInSettings){
        if ([ClipConsentQa]::PointerSettleMs -eq 0) {[ClipConsentQa]::HoverTitle($hwnd)}
        [ClipConsentQa]::Click($hwnd,62,22)
        Start-Sleep -Milliseconds 250
        [ClipConsentQa]::Chord(0x23,@()) # End selects Preferences in the actual menu
        [ClipConsentQa]::Chord(0x0D,@())
        Start-Sleep -Milliseconds 500
    }
    # Public predecessors keep their own Settings layout.
    if ([ClipConsentQa]::PointerSettleMs -eq 0) {[ClipConsentQa]::HoverTitle($hwnd)}
    if($Predecessor){[ClipConsentQa]::Click($hwnd,35,69)}else{[ClipConsentQa]::Click($hwnd,36,93)}
    if($LegacyFormat){
        Await { (Test-Path -LiteralPath $legacy -PathType Leaf) -eq (!$Enabled) } "Legacy Settings did not save off=$(!$Enabled)"
    }else{
        try {
            Await { (Test-Path -LiteralPath $choice -PathType Container) -eq $Enabled } "Settings did not persist opt-in=$Enabled"
        } catch {
            # Keep what was on screen, so a missed switch can be told from a rejected change.
            Add-Type -AssemblyName System.Drawing
            $screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds
            $shot=New-Object Drawing.Bitmap $screen.Width,$screen.Height
            $paint=[Drawing.Graphics]::FromImage($shot)
            $paint.CopyFromScreen(0,0,0,0,$shot.Size)
            $null=New-Item -ItemType Directory -Force settings-failure
            $shot.Save((Join-Path (Resolve-Path settings-failure) "$Family-$Scenario.png"))
            $paint.Dispose(); $shot.Dispose()
            throw
        }
    }
}

function Ack($Command,$Want,$Expected) {
    $reply=(& $Probe $Command $exe $Want | Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $reply -cne $Expected){throw "$Command $Want returned '$reply', expected '$Expected'"}
    Write-Host "PASS verified owner $Family $Command $Want -> $reply"
}
try {
    [ClipConsentQa]::Begin()
    $provenance=Get-Content 'checks/binding-build.json' -Raw | ConvertFrom-Json
    $binding=$provenance.payloads.$Family
    if ($provenance.source -cne $env:GITHUB_SHA -or $provenance.version -ne $version -or
        $provenance.app_id -ne 'native.clip' -or $binding.exe -ne 'Buffer.exe' -or
        $binding.setup_sha256 -ine $sum -or $binding.exe_sha256 -notmatch '^[0-9a-f]{64}$') {
        throw 'Candidate receipt differs from exact build identity'
    }
    $upgrading=$Scenario -ne 'clean'
    if ($upgrading) {
        $old=Join-Path $env:RUNNER_TEMP $oldAsset
        Invoke-WebRequest "https://github.com/native-rs/clip/releases/download/v$oldVersion/$oldAsset" -OutFile $old -TimeoutSec 90
        if ((Get-FileHash $old -Algorithm SHA256).Hash -ine $oldHash) {throw "Wrong public v$oldVersion setup"}
        Run-Setup $old $setupArgs
        if ((Get-Item $exe).VersionInfo.ProductVersion -ne $oldVersion) {throw "Public previous installer did not install v$oldVersion"}
        $beforeArp=Get-ItemProperty $arpPath
        Open-Standalone
        Probe-Key @(0x11,0x12) $true $true "public v$oldVersion fallback before upgrade"
        Toggle-Setting $true -Predecessor:($oldVersion -in '0.9.7','0.9.8')
        Close-Panel
        Probe-Key @(0x5B) $true $false "public v$oldVersion owns key only after actual user consent"
        Close-Panel
        $consent=(Get-Item -LiteralPath $choice).CreationTimeUtc
        Exit-Clip
    }
    # For the candidate, move and press immediately, as a user can. The popup
    # must resolve caption vs switch against this event, not an earlier frame.
    [ClipConsentQa]::PointerSettleMs=0
    Run-Setup $setup $setupArgs
    $engine=Get-Item -LiteralPath $exe
    $engineBytes=$engine.Length
    $package=Get-Item -LiteralPath $setup
    $knownHash=(Get-FileHash $exe -Algorithm SHA256).Hash.ToLowerInvariant()
    $newArp=Get-ItemProperty $arpPath
    if ($knownHash -cne $binding.exe_sha256 -or $newArp.DisplayVersion -ne $version -or
        (Get-Item $exe).VersionInfo.ProductVersion -ne $version) {
        throw 'Installed PE/version/receipt do not match exact build'
    }
    if ($upgrading -and ($beforeArp.UninstallString -ne $newArp.UninstallString -or
        $consent -ne (Get-Item -LiteralPath $choice).CreationTimeUtc)) {
        throw 'Upgrade changed family or replaced explicit local consent'
    }
    Ack 'persist' 'off' 'Deferred'
    Open-Standalone
    Probe-Key @(0x5B) $false $true "$Scenario cold OFF passes Win+V before any Bridge reconcile"
    Ack 'check' 'off' 'Applied(NotOwned)'
    if ($upgrading) {
        Ack 'persist' 'on' 'Applied(Owned)'
        if ($consent -ne (Get-Item -LiteralPath $choice).CreationTimeUtc) {throw 'Enable changed old user consent'}
    } else {
        Ack 'persist' 'on' 'Applied(NotOwned)'
        Probe-Key @(0x5B) $false $true 'Hub enable does not create consent'
        Probe-Key @(0x11,0x12) $true $true 'standalone Ctrl+Alt+V with no consent'
        Toggle-Setting $true
        Close-Panel
    }
    Probe-Key @(0x5B) $true $false "$Scenario intentional consent gives ownership"
    # IsWindowVisible is true for a minimized HWND. It must restore on the
    # first explicit open, never toggle to hidden and require a second press.
    $panel=[ClipConsentQa]::GetForegroundWindow()
    if ([ClipConsentQa]::Owner($panel) -ne $App.Id) {throw 'Expected current installed Clip before minimizing'}
    [void][ClipConsentQa]::ShowWindow($panel,6)
    Await { [ClipConsentQa]::IsIconic($panel) } 'Clip fixture did not minimize'
    Probe-Key @(0x5B) $true $false 'single Win+V restores minimized Clip'
    if ([ClipConsentQa]::IsIconic($panel)) {throw 'Shortcut failed to restore resident panel'}
    Ack 'check' 'on' 'Applied(Owned)'
    Close-Panel
    Ack 'persist' 'off' 'Applied(NotOwned)'
    if(!(Test-Path $choice -PathType Container)){throw 'Hub OFF erased local consent'}
    Ack 'check' 'on' 'Conflict'
    Probe-Key @(0x5B) $false $true 'live disable and stale enable keep Win+V with Windows'
    Probe-Key @(0x11) $false $true 'normal Ctrl+V passes while disabled'
    Probe-Key @(0x11,0x12) $true $true 'standalone Ctrl+Alt+V remains live while disabled'
    Close-Panel
    Exit-Clip
    Ack 'check' 'off' 'Deferred'
    Open-Standalone
    Probe-Key @(0x5B) $false $true 'cold restart respects OFF despite saved positive consent before any Bridge reconcile'
    Ack 'check' 'off' 'Applied(NotOwned)'
    Ack 'persist' 'on' 'Applied(Owned)'
    Probe-Key @(0x5B) $true $false 'live re-enable reacquires with saved explicit consent'
    Toggle-Setting $false
    Close-Panel
    Probe-Key @(0x5B) $false $true 'local Settings alone releases Win+V on explicit withdrawal while Hub is enabled'
    Ack 'check' 'on' 'Applied(NotOwned)'
    Exit-Clip
    Run-Setup (Join-Path $dir $remove) $setupArgs
    Await { !(Test-Path (Join-Path $dir $remove)) } 'Owned uninstaller did not clean up'
    if((Test-Path $exe) -or (Test-Path $arpPath)){throw 'Uninstall left the installed program behind'}
    $proof=(New-Item -ItemType Directory -Force binding-evidence).FullName
    $kind=if ($Family -eq 'inno') {'inno'} else {'native-setup'}
    [ordered]@{
        schema='native.binding-evidence.v1'; repository_id=[long]$env:GITHUB_REPOSITORY_ID; component='native.clip';
        tag="v$version"; source_commit=$provenance.source; sdk_rev=$provenance.sdk; bridge_rev=$provenance.bridge;
        scenario=$Scenario; platform='windows-x64'; hostArch=[Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString(); hostOS=(Get-CimInstance Win32_OperatingSystem).Caption; packages=@(
            [ordered]@{family=$kind; asset_name=$package.Name; asset_bytes=$package.Length; asset_sha256=$binding.setup_sha256;
                installed_exe=$engine.Name; installed_exe_bytes=$engineBytes; installed_exe_sha256=$knownHash;
                arp_identity=$arp; windows_run_id=[long]$env:GITHUB_RUN_ID}
        )
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $proof "$Family-$Scenario.json") -Encoding utf8NoBOM
} finally {
    if($App -and !$App.HasExited){$App.Kill();$App.WaitForExit()}
    [ClipConsentQa]::End()
    $fixture.Dispose()
    if($previousDpi -ne [IntPtr]::Zero){[void][ClipConsentQa]::SetThreadDpiAwarenessContext($previousDpi)}
}
