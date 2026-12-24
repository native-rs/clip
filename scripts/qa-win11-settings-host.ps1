# Passive recognition of the known Windows 11 setup overlay only. No clicks,
# close, process termination, privacy choice, registry edit or product launch.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet(100,150)][int]$Scale)
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:GITHUB_ACTIONS -cne 'true' -or
   $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or
   !$env:GITHUB_OUTPUT -or (Get-Process Buffer -ErrorAction SilentlyContinue)){
    throw 'Only before Clip is installed/started on a disposable hosted desktop'
}
$installDir=Join-Path $env:LOCALAPPDATA 'Programs/native/Clip Preview'
if(Test-Path $installDir){throw 'Expected fresh host before installer'}
$os=Get-CimInstance Win32_OperatingSystem
$arch=[Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
if($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 22000 -or $arch -cne 'Arm64'){throw 'Expected Windows 11 ARM64 client'}
$dir=(Resolve-Path target/win11-arm).Path
$settings=Get-Content (Join-Path $dir 'settings-readiness-failure.json') -Raw | ConvertFrom-Json
$wanted=[int]($Scale*96/100)
if($settings.status -cne 'settings-unavailable-before-install' -or $settings.wantedDpi -ne $wanted -or
   $settings.actualDpi -eq $wanted -or $settings.attempts -ne 3 -or $settings.beforeProductLaunch -ne $true -or
   !(Test-Path (Join-Path $dir 'settings-readiness-failure.png') -PathType Leaf)){
    throw 'Missing exact exhausted Settings diagnostic'
}
if(Get-Process SystemSettings -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne ([IntPtr]::Zero)){
    throw 'Settings became available; not a known unavailable host'
}
./scripts/qa-win11-desktop.ps1
Add-Type -AssemblyName System.Windows.Forms,UIAutomationClient,UIAutomationTypes
Add-Type -TypeDefinition @'
using System; using System.Diagnostics; using System.Runtime.InteropServices; using System.Text;
public static class ClipSettingsHost {
 [StructLayout(LayoutKind.Sequential)] public struct Point {public int X,Y;}
 [StructLayout(LayoutKind.Sequential)] public struct Rect {public int L,T,R,B;}
 [StructLayout(LayoutKind.Sequential)] struct MI {public uint cb;public Rect Monitor,Work;public uint flags;}
 [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr v);
 [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
 [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
 [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h,uint flag);
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassNameW(IntPtr h,StringBuilder name,int n);
 [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h,uint f);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern bool GetMonitorInfoW(IntPtr h,ref MI info);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h,out Rect r);
 public static Rect Monitor(IntPtr h){var mi=new MI{cb=(uint)Marshal.SizeOf<MI>()};if(!GetMonitorInfoW(MonitorFromWindow(h,2),ref mi))throw new Exception("No display monitor");return mi.Monitor;}
 public static uint Pid(IntPtr h){uint p;GetWindowThreadProcessId(h,out p);return p;}
 public static IntPtr At(int x,int y){return GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2);}
 public static string Class(IntPtr h){var s=new StringBuilder(160);GetClassNameW(h,s,s.Capacity);return s.ToString();}
}
'@
$old=[ClipSettingsHost]::SetThreadDpiAwarenessContext([IntPtr](-4));$measure=$null
try{
    # Merely creating (not showing/activating) a DPI-aware test window measures
    # actual DPI. It neither clicks nor tries to dismiss the system overlay.
    $measure=[Windows.Forms.Form]::new()
    $dpi=[ClipSettingsHost]::GetDpiForWindow($measure.Handle)
    if($dpi -ne $settings.actualDpi -or $dpi -eq $wanted){throw 'Display changed since diagnostics; cannot classify known host'}
    if([Windows.Forms.Screen]::AllScreens.Count -ne 1){throw 'Expected one disposable monitor'}
    $cover=[ClipSettingsHost]::GetForegroundWindow()
    if($cover -eq [IntPtr]::Zero){throw 'No current foreground host'}
    $m=[ClipSettingsHost]::Monitor($cover)
    $owners=@(foreach($a in 0.15,0.5,0.85){foreach($b in 0.15,0.5,0.85){[ClipSettingsHost]::At(($m.L+[int](($m.R-$m.L)*$a)),($m.T+[int](($m.B-$m.T)*$b)))}})
    if($owners.Count -ne 9 -or @($owners | Where-Object {$_ -ne $cover}).Count){throw 'Unexpected or mixed window occlusion'}
    $box=[ClipSettingsHost+Rect]::new()
    if(![ClipSettingsHost]::GetWindowRect($cover,[ref]$box) -or $box.L -gt $m.L -or $box.T -gt $m.T -or
       $box.R -lt $m.R -or $box.B -lt $m.B){throw 'Foreground does not cover the whole monitor'}
    $proc=Get-Process -Id ([ClipSettingsHost]::Pid($cover)) -ErrorAction Stop
    $source=$proc.Path;$official=Join-Path $env:SystemRoot 'System32/WWAHost.exe';$class=[ClipSettingsHost]::Class($cover)
    if($source -ine [IO.Path]::GetFullPath($official) -or $class -cne 'Windows.UI.Core.CoreWindow' -or
       $proc.SessionId -ne (Get-Process -Id $PID).SessionId){throw 'Unexpected foreground host; no classification'}
    $sig=Get-AuthenticodeSignature -LiteralPath $source
    if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)'){
        throw 'Full-screen host identity could not be verified'
    }
    # Read-only UIA also identifies the *specific* setup screen. Do not select,
    # invoke, focus, accept or send input to any system element.
    $headline='Choose privacy settings for your device'
    $root=[Windows.Automation.AutomationElement]::FromHandle($cover)
    $name=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$headline)
    $hits=@($root.FindAll([Windows.Automation.TreeScope]::Subtree,$name) | Where-Object {!$_.Current.IsOffscreen})
    if($hits.Count -lt 1 -or [ClipSettingsHost]::GetForegroundWindow() -ne $cover){
        throw 'Specific visible Windows privacy setup headline not verified; no classification'
    }
    $reason='Windows privacy setup (verified signed Microsoft WWAHost) occupies every sampled point; three supported Settings activations failed before product launch.'
    $proof=[ordered]@{
        status='not-tested-settings-unavailable';beforeProductLaunch=$true;scale=$Scale;dpi=$dpi;os=$os.Caption;hostArch=$arch;
        monitorWidth=$m.R-$m.L;monitorHeight=$m.B-$m.T;probeCount=9;reason=$reason;systemHostSigner=$sig.SignerCertificate.Subject;
        systemHostPath=$source;systemRoot=$env:SystemRoot;systemHostClass=$class;settings=$settings;oobeHeadline=$headline
    }
    $proof | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $dir 'desktop-capability.json') -Encoding utf8NoBOM
    @('eligible=false','interactive=false') | Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8NoBOM
    "**Windows 11 ARM64 at $Scale%: NOT TESTED (host did not reach requested DPI).** $reason" | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8NoBOM
    Write-Warning $reason
}finally{
    if($measure){$measure.Dispose()}
    if($old -ne [IntPtr]::Zero){[void][ClipSettingsHost]::SetThreadDpiAwarenessContext($old)}
}
