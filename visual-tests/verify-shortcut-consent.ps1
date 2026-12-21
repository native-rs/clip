param([Parameter(Mandatory)][ValidateSet('inno','native-preview')][string]$Family,
      [ValidateSet('clean','upgrade-legacy-off','upgrade-legacy-on')][string]$Scenario='clean')
$ErrorActionPreference='Stop'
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
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetWindowsHookEx(int type,Proc proc,IntPtr module,uint thread);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook,int code,IntPtr wp,IntPtr lp);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll",SetLastError=true)] static extern uint SendInput(uint count,Input[] inputs,int size);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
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
    public static void Click(IntPtr hwnd,int xFromRight,int y) {
        Rect rect; if(!GetClientRect(hwnd,out rect)) throw new Win32Exception();
        double scale=GetDpiForWindow(hwnd)/96.0; if(scale==0) throw new Win32Exception();
        var pt=new Point{x=rect.r-(int)Math.Round(scale*xFromRight),y=(int)Math.Round(scale*y)};
        if(!ClientToScreen(hwnd,ref pt) || !SetCursorPos(pt.x,pt.y)) throw new Win32Exception();
        // In Settings the pointer starts over the caption; let the window see it enter the client area first.
        System.Threading.Thread.Sleep(120);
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
$profile=Join-Path $env:RUNNER_TEMP "Clip-consent-$Family-$Scenario"
$env:BUFFER_TEST_DIR=$profile
$choice=Join-Path $profile 'use-clip-win-v-v1'
$legacy=Join-Path $profile 'keep-system-win-v'
$probe=Join-Path $env:LOCALAPPDATA 'native/components'
$version=(Get-Content 'checks/version.txt' -Raw).Trim()
if ($Family -eq 'inno') {
    $setup=(Resolve-Path "dist/Clip-Setup-$version.exe").Path
    $sum=(Get-Content 'checks/inno.sha256' -Raw).Trim()
    $dir=Join-Path $env:LOCALAPPDATA 'Programs/Buffer'
    $setupArgs=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/MERGETASKS="!startup,!desktopicon"')
    $remove='unins000.exe'
    $oldAsset='Clip-Setup-0.9.6.exe'
    $oldHash='b149b398846db45548c35bad6ebc50449b1885074c9fb9355c56be52f446c913'
    $arp='Buffer.Clipboard_is1'
} else {
    $setup=(Resolve-Path "dist/packages/Clip-Preview-Setup-$version-x64.exe").Path
    $sum=(Get-Content 'checks/preview.sha256' -Raw).Trim()
    $dir=Join-Path $env:LOCALAPPDATA 'Programs/native/Clip Preview'
    $setupArgs=@('/silent')
    $remove='Uninstall.exe'
    $oldAsset='Clip-Preview-Setup-0.9.6-x64.exe'
    $oldHash='eac417a787880c97787fdded926568e066dec445ae34b78d0eb82d7e3b1827e2'
    $arp='native.Clip.Preview_is1'
}
$exe=Join-Path $dir 'Buffer.exe'
if((Get-FileHash $setup -Algorithm SHA256).Hash -ine $sum){ throw 'Unexpected installer bytes' }
# Native Setup removes its uninstaller asynchronously and may leave an empty
# install directory. No previous program, owned uninstaller or ARP receipt may remain.
$arpPath=Join-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' $arp
if((Test-Path $profile) -or (Test-Path $exe) -or (Test-Path (Join-Path $dir $remove)) -or (Test-Path $arpPath)){
    throw 'Expected independent fixture with no Clip installation'
}
foreach($id in 'hub','shell','srez','path'){if(Test-Path (Join-Path $probe "native.$id.path")){throw "Not a standalone runner: $id"}}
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
function Toggle-Setting([bool]$Enabled,[switch]$LegacyFormat,[switch]$AlreadyInSettings) {
    # These use the actual More menu, Preferences, and GPUI toggle switch at current DPI.
    $hwnd=[ClipConsentQa]::GetForegroundWindow()
    if(!(Is-ClipForeground)){throw 'Expected actual panel focused before settings'}
    if(!$AlreadyInSettings){
        [ClipConsentQa]::Click($hwnd,62,22)
        Start-Sleep -Milliseconds 250
        [ClipConsentQa]::Chord(0x23,@()) # End selects Preferences in the actual menu
        [ClipConsentQa]::Chord(0x0D,@())
        Start-Sleep -Milliseconds 500
    }
    # Public predecessors keep their own Settings layout.
    if($LegacyFormat){[ClipConsentQa]::Click($hwnd,35,69)}else{[ClipConsentQa]::Click($hwnd,36,93)}
    if($LegacyFormat){
        Await { (Test-Path -LiteralPath $legacy -PathType Leaf) -eq (!$Enabled) } "Legacy Settings did not save off=$(!$Enabled)"
    }else{
        try {
            Await { (Test-Path -LiteralPath $choice -PathType Container) -eq $Enabled } "Settings did not persist opt-in=$Enabled"
        } finally {
            # Keep the real Settings page: on failure it tells a missed switch from a rejected change.
            Start-Sleep -Milliseconds 400 # the switch repaints after the choice is stored
            Add-Type -AssemblyName System.Drawing
            $screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds
            $shot=New-Object Drawing.Bitmap $screen.Width,$screen.Height
            $paint=[Drawing.Graphics]::FromImage($shot)
            $paint.CopyFromScreen(0,0,0,0,$shot.Size)
            $null=New-Item -ItemType Directory -Force settings-page
            $shot.Save((Join-Path (Resolve-Path settings-page) "$Family-$Scenario-$Enabled.png"))
            $paint.Dispose(); $shot.Dispose()
        }
    }
}
try {
    [ClipConsentQa]::Begin()
    Focus-Fixture
    [ClipConsentQa]::Chord(0x56,@(0x5B))
    Await { [ClipConsentQa]::VDown -eq 1 -and [ClipConsentQa]::VUp -eq 1 } 'Runner cannot observe the synthetic Windows chord'
    if($Scenario -ne 'clean'){
        # Install the exact public immediate predecessor; never synthesize its preference.
        $old=Join-Path $env:RUNNER_TEMP $oldAsset
        Invoke-WebRequest "https://github.com/native-rs/clip/releases/download/v0.9.6/$oldAsset" -OutFile $old
        if((Get-FileHash $old -Algorithm SHA256).Hash -ine $oldHash){throw 'Wrong public predecessor bytes'}
        $arpPath=Join-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' $arp
        Run-Setup $old $setupArgs
        if((Get-Item $exe).VersionInfo.ProductVersion -ne '0.9.6' -or
           (Get-ItemPropertyValue $arpPath 'DisplayVersion') -ne '0.9.6'){throw 'Could not stage exact public 0.9.6'}
        if(Test-Path $choice){throw 'Unexpected positive preference in 0.9.6'}
        Open-Standalone
        Probe-Key @(0x5B) $true $false 'public 0.9.6 uses default Win+V with no consent record'
        Toggle-Setting $false -LegacyFormat
        if($Scenario -eq 'upgrade-legacy-on'){
            Toggle-Setting $true -LegacyFormat -AlreadyInSettings
            Close-Panel
            Probe-Key @(0x5B) $true $false 'public 0.9.6 explicit ON uses Win+V but persists no affirmative record'
        }
        # The supported shutdown command closes the old instance whether its
        # panel has foreground or not; Escape behavior has its own gate.
        Exit-Clip
        $hadLegacyOff=Test-Path $legacy -PathType Leaf
        $legacyDigest=if($hadLegacyOff){(Get-FileHash $legacy -Algorithm SHA256).Hash}else{''}
        if($hadLegacyOff -ne ($Scenario -eq 'upgrade-legacy-off')){throw 'Wrong predecessor preference'}
        Run-Setup $setup $setupArgs
        if((Get-Item $exe).VersionInfo.ProductVersion -ne $version -or
           (Get-ItemPropertyValue $arpPath 'DisplayVersion') -ne $version -or
           ([IO.File]::ReadAllText((Join-Path $probe 'native.clip.path')) -ine $exe)){throw 'Installer did not update existing owned path and receipt'}
        if(Test-Path $choice){throw 'Upgrade manufactured consent on behalf of the user'}
        if($hadLegacyOff -ne (Test-Path $legacy -PathType Leaf) -or
           ($hadLegacyOff -and (Get-FileHash $legacy -Algorithm SHA256).Hash -ne $legacyDigest)){
           throw 'Upgrade changed the old OFF preference'
        }
        Open-Standalone
        Probe-Key @(0x5B) $false $true "$Scenario upgraded Win+V stays with Windows"
        Probe-Key @(0x11,0x12) $true $true "$Scenario upgraded fallback works"
        Toggle-Setting $true
        Close-Panel
        Probe-Key @(0x5B) $true $false "$Scenario new affirmative choice uses Win+V"
        Exit-Clip
        Run-Setup (Join-Path $dir $remove) $setupArgs
        Await { !(Test-Path (Join-Path $dir $remove)) } 'Owned uninstaller did not clean up'
        if((Test-Path $exe) -or (Test-Path $arpPath) -or !(Test-Path $choice -PathType Container)){
            throw 'Uninstall left the installed program behind or erased explicit user preference'
        }
        Write-Host "PASS $Family $Scenario public 0.9.6 -> candidate $version"
        return
    }
    Run-Setup $setup $setupArgs
    if((Test-Path $choice) -or (Test-Path $legacy)){throw 'Clean installer changed a shortcut preference'}
    Open-Standalone
    Probe-Key @(0x5B) $false $true 'fresh Win+V stays with Windows'
    Probe-Key @(0x11,0x12) $true $true 'fresh Ctrl+Alt+V opens without any helper'
    Toggle-Setting $true
    Close-Panel
    Probe-Key @(0x11) $false $true 'normal Ctrl+V is not intercepted'
    Probe-Key @(0x5B) $true $false 'explicit opt-in uses Win+V'
    Close-Panel
    Exit-Clip
    Run-Setup $setup $setupArgs
    if(!(Test-Path $choice -PathType Container)){throw 'Reinstall erased explicit consent'}
    Open-Standalone
    Probe-Key @(0x5B) $true $false 'explicit choice survives reinstall and restart'
    Toggle-Setting $false
    Close-Panel
    Probe-Key @(0x5B) $false $true 'live opt-out restores Windows'
    Probe-Key @(0x11,0x12) $true $true 'alternate shortcut survives opt-out'
    Close-Panel
    Exit-Clip
    Open-Standalone
    Probe-Key @(0x5B) $false $true 'opt-out survives restart'
    Focus-Fixture
    Run-Setup $exe @()
    Await { Is-ClipForeground } 'Normal installed executable cannot open the running Clip'
    Close-Panel
    Exit-Clip
    Run-Setup (Join-Path $dir $remove) $setupArgs
    Await { !(Test-Path (Join-Path $dir $remove)) } 'Owned uninstaller did not clean up'
    if((Test-Path $exe) -or (Test-Path $arpPath)){throw 'Uninstall left the installed program behind'}
    Focus-Fixture
    [ClipConsentQa]::VDown=0; [ClipConsentQa]::VUp=0
    [ClipConsentQa]::Chord(0x56,@(0x5B))
    Await { [ClipConsentQa]::VDown -eq 1 -and [ClipConsentQa]::VUp -eq 1 } 'Windows chord was still intercepted after uninstall'
    Write-Host "PASS $Family opt-in/opt-out lifecycle, reinstall, no helpers, and uninstall"
} finally {
    if($App -and !$App.HasExited){$App.Kill();$App.WaitForExit()}
    [ClipConsentQa]::End()
    $fixture.Dispose()
}
