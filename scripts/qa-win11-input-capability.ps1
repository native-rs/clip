# No Native component runs in this probe. Never dismiss/accept a Windows prompt.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet(100,150)][int]$Scale)
$ErrorActionPreference='Stop'
if ($env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or !$env:GITHUB_OUTPUT -or (Get-Process Buffer -ErrorAction SilentlyContinue)){throw 'Only before Clip is installed/started on a disposable hosted desktop'}
$os=Get-CimInstance Win32_OperatingSystem
if($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 22000 -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'Arm64'){throw 'Expected Windows 11 ARM64 client'}
./scripts/qa-win11-desktop.ps1
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;using System.Runtime.InteropServices;using System.Text;
public static class ClipCapability {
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
 [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h,IntPtr order,int x,int y,int w,int height,uint flags);
 public static Rect Monitor(IntPtr h){var mi=new MI{cb=(uint)Marshal.SizeOf<MI>()};if(!GetMonitorInfoW(MonitorFromWindow(h,2),ref mi))throw new Exception("No primary monitor");return mi.Monitor;}
 public static void Cover(IntPtr h,Rect r){if(Pid(h)!=(uint)System.Diagnostics.Process.GetCurrentProcess().Id || !SetWindowPos(h,new IntPtr(-1),r.L,r.T,r.R-r.L,r.B-r.T,0x10))throw new Exception("Test form unavailable");}
 public static uint Pid(IntPtr h){uint p;GetWindowThreadProcessId(h,out p);return p;}
 public static IntPtr At(int x,int y){return GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2);}
 public static string Class(IntPtr h){var s=new StringBuilder(160);GetClassNameW(h,s,s.Capacity);return s.ToString();}
}
'@
$old=[ClipCapability]::SetThreadDpiAwarenessContext([IntPtr](-4));$fixture=$null
try{
 $fixture=[Windows.Forms.Form]::new();$fixture.Text='Clip CI desktop capability';$fixture.FormBorderStyle='None';$fixture.ShowInTaskbar=$false;$fixture.TopMost=$true;$fixture.Show()
 $m=[ClipCapability]::Monitor($fixture.Handle);[ClipCapability]::Cover($fixture.Handle,$m);$fixture.Activate()
 for($i=0;$i -lt 6;$i++){[Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 100}
 $hwnd=$fixture.Handle;$dpi=[ClipCapability]::GetDpiForWindow($hwnd)
 if($dpi -ne $Scale*96/100){throw "Test form is $dpi DPI, not $Scale percent"}
 $owners=@(foreach($a in 0.15,0.5,0.85){foreach($b in 0.15,0.5,0.85){[ClipCapability]::At(($m.L+[int](($m.R-$m.L)*$a)),($m.T+[int](($m.B-$m.T)*$b)))}})
 $unique=@($owners | Sort-Object -Unique);$interactive=$true;$reason='';$signer=$null;$source=$null;$class=$null
 if($unique.Count -eq 1 -and $unique[0] -ne $hwnd){
    $cover=$unique[0];$box=[ClipCapability+Rect]::new()
    if(![ClipCapability]::GetWindowRect($cover,[ref]$box)){throw 'Unrecognised desktop occlusion'}
    $process=Get-Process -Id ([ClipCapability]::Pid($cover)) -ErrorAction Stop
    $source=$process.Path;$official=Join-Path $env:SystemRoot 'System32/WWAHost.exe';$class=[ClipCapability]::Class($cover)
    if($source -ine [IO.Path]::GetFullPath($official) -or $class -cne 'Windows.UI.Core.CoreWindow' -or
       $box.L -gt $m.L -or $box.T -gt $m.T -or $box.R -lt $m.R -or $box.B -lt $m.B){throw "Unexpected host covers test form: $($process.Name), $([ClipCapability]::Class($cover)); no passing or blocked product result"}
    $signature=Get-AuthenticodeSignature -LiteralPath $source
    if($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)'){throw 'Full-screen host identity could not be verified'}
    $signer=$signature.SignerCertificate.Subject;$interactive=$false
    $reason='Before Clip was started, Microsoft Windows WWAHost covered a full-screen test form at all 9 probe points. No product UI or input verdict is possible.'
 }elseif($unique.Count -ne 1 -or $unique[0] -ne $hwnd){throw 'Test form is partly occluded by an unexpected window; cannot classify host'}
 $status=if($interactive){'available'}else{'not-tested-host-overlay'}
 $proof=[ordered]@{status=$status;beforeProductLaunch=$true;scale=$Scale;dpi=$dpi;os=$os.Caption;hostArch=[Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString();monitorWidth=$m.R-$m.L;monitorHeight=$m.B-$m.T;probeCount=$owners.Count;reason=$reason;systemHostSigner=$signer;systemHostPath=$source;systemRoot=$env:SystemRoot;systemHostClass=$class}
 $dest=(New-Item -ItemType Directory -Force target/win11-arm).FullName
 $proof | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dest 'desktop-capability.json') -Encoding utf8NoBOM
 "eligible=true" | Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8NoBOM
 "interactive=$($interactive.ToString().ToLowerInvariant())" | Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8NoBOM
 if(!$interactive){Write-Warning $reason;"**Windows 11 ARM64 at $Scale%: NOT TESTED (host overlay).** $reason" | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8NoBOM}
 Write-Host ($proof | ConvertTo-Json -Compress)
}finally{if($fixture){$fixture.Dispose()};if($old -ne [IntPtr]::Zero){[void][ClipCapability]::SetThreadDpiAwarenessContext($old)}}
