# Windows resource pilot: exact public installers, same disposable machine and fixture per AB/BA.
param([ValidateSet('99-12','12-99','12-cand','cand-12')][string]$Order,[string]$Candidate,[string]$CandidateEngine,[string]$CandidateSetup)
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or (Get-Process Buffer -ErrorAction SilentlyContinue)){throw 'Only a clean disposable Windows runner'}
Add-Type -AssemblyName System.Drawing,System.Windows.Forms
Add-Type -TypeDefinition @'
using System;using System.Runtime.InteropServices;using System.Threading;using System.IO;using System.Diagnostics;
public static class ClipResource {
 [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowW(string c,string n);
 [DllImport("user32.dll",SetLastError=true)] static extern bool OpenClipboard(IntPtr h);
 [DllImport("user32.dll")] static extern bool CloseClipboard();
 [DllImport("user32.dll")] static extern bool EmptyClipboard();
 [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetClipboardData(uint f,IntPtr h);
 [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint f);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern uint RegisterClipboardFormatW(string f);
 [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr GlobalAlloc(uint f,UIntPtr n);
 [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr h);
 [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr h);
 [DllImport("kernel32.dll")] static extern IntPtr GlobalFree(IntPtr h);
 [DllImport("kernel32.dll")] static extern UIntPtr GlobalSize(IntPtr h);
 [StructLayout(LayoutKind.Sequential)] struct Message {public IntPtr h;public uint m;public UIntPtr w;public IntPtr l;public uint t;public int x,y;public uint p;}
 [DllImport("user32.dll")] static extern bool PeekMessageW(out Message m,IntPtr w,uint a,uint b,uint remove);
 static void Open(IntPtr owner){int err=0;for(int i=0;i<80;i++){if(OpenClipboard(owner))return;err=Marshal.GetLastWin32Error();Message m;PeekMessageW(out m,owner,0,0,0);Thread.Sleep(30);}throw new System.ComponentModel.Win32Exception(err,"Fixture clipboard unavailable");}
 public static void Put(IntPtr owner,uint[] fmts,byte[][] bytes){Open(owner);try{if(!EmptyClipboard())throw new Exception("Empty clipboard");for(int i=0;i<fmts.Length;i++){IntPtr h=GlobalAlloc(2,(UIntPtr)bytes[i].Length);if(h==IntPtr.Zero)throw new OutOfMemoryException();try{var p=GlobalLock(h);if(p==IntPtr.Zero)throw new Exception("GlobalLock");try{Marshal.Copy(bytes[i],0,p,bytes[i].Length);}finally{GlobalUnlock(h);}if(SetClipboardData(fmts[i],h)==IntPtr.Zero)throw new System.ComponentModel.Win32Exception();h=IntPtr.Zero;}finally{if(h!=IntPtr.Zero)GlobalFree(h);}}}finally{CloseClipboard();}}
 public static byte[] Read(IntPtr owner,uint fmt){Open(owner);try{var h=GetClipboardData(fmt);if(h==IntPtr.Zero)return null;ulong n=GlobalSize(h).ToUInt64();if(n>24*1024*1024||n==0)return null;var p=GlobalLock(h);if(p==IntPtr.Zero)return null;try{var bytes=new byte[(int)n];Marshal.Copy(p,bytes,0,bytes.Length);return bytes;}finally{GlobalUnlock(h);}}finally{CloseClipboard();}}
 [StructLayout(LayoutKind.Sequential)] public struct Counters {public ulong ReadOperations,WriteOperations,OtherOperations,ReadBytes,WriteBytes,OtherBytes;}
 [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetProcessIoCounters(IntPtr process,out Counters c);
 public static Counters Io(Process p){Counters c;if(!GetProcessIoCounters(p.Handle,out c))throw new System.ComponentModel.Win32Exception();return c;}
 [StructLayout(LayoutKind.Sequential)] struct Point {public int x,y;}
 [StructLayout(LayoutKind.Sequential)] struct Rect {public int l,t,r,b;}
 [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h,out Rect r);
 [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h,ref Point p);
 [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
 [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
 [DllImport("user32.dll")] static extern void mouse_event(uint f,uint x,uint y,uint data,UIntPtr extra);
 public static void Click(IntPtr hwnd,int x,int y){double scale=GetDpiForWindow(hwnd)/96.0;var p=new Point{x=(int)Math.Round(x*scale),y=(int)Math.Round(y*scale)};if(GetForegroundWindow()!=hwnd||!ClientToScreen(hwnd,ref p)||!SetCursorPos(p.x,p.y))throw new Exception("Wrong foreground");Thread.Sleep(200);if(GetForegroundWindow()!=hwnd)throw new Exception("Lost foreground");mouse_event(2,0,0,0,UIntPtr.Zero);mouse_event(4,0,0,0,UIntPtr.Zero);}
 public static IntPtr Controller(){return FindWindowW("Buffer.Clipboard.Panel",null);}
 public static uint Owner(IntPtr h){uint p;GetWindowThreadProcessId(h,out p);return p;}
 public static byte[][] Picture(int seed){int w=1600,h=1080;byte[] px=new byte[w*h*4];new Random(seed).NextBytes(px);for(int i=3;i<px.Length;i+=4)px[i]=255;
 var dib=new byte[40+px.Length];Buffer.BlockCopy(BitConverter.GetBytes(40),0,dib,0,4);Buffer.BlockCopy(BitConverter.GetBytes(w),0,dib,4,4);Buffer.BlockCopy(BitConverter.GetBytes(h),0,dib,8,4);dib[12]=1;dib[14]=32;Buffer.BlockCopy(BitConverter.GetBytes(px.Length),0,dib,20,4);for(int y=0;y<h;y++)Buffer.BlockCopy(px,y*w*4,dib,40+(h-y-1)*w*4,w*4);return new[]{px,dib};}
}
'@
# Avoid test runner process IO confusing Clip counters: prepare all fixture pictures before startup.
$frames=@();for($i=0;$i -lt 6;$i++){
 $b=[ClipResource]::Picture(20261224+$i);$im=[Drawing.Bitmap]::new(1600,1080,[Drawing.Imaging.PixelFormat]::Format32bppArgb);$stream=[IO.MemoryStream]::new()
 try{$bits=$im.LockBits([Drawing.Rectangle]::new(0,0,1600,1080),[Drawing.Imaging.ImageLockMode]::WriteOnly,[Drawing.Imaging.PixelFormat]::Format32bppArgb);try{if($bits.Stride -ne 6400){throw 'Wrong stride'};[Runtime.InteropServices.Marshal]::Copy([byte[]]$b[0],0,$bits.Scan0,$b[0].Length)}finally{$im.UnlockBits($bits)};$im.Save($stream,[Drawing.Imaging.ImageFormat]::Png);$frames+=@{png=$stream.ToArray();dib=$b[1]}}finally{$stream.Dispose();$im.Dispose()}
}
$sha={param([byte[]]$bytes)if($bytes){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))}}
$root=(New-Item -ItemType Directory -Force target/resource-pilot).FullName
$versions=@{'0.9.9'=@{setup='c20117c8e910a037913f87cccf65cae86dce2ebce2962dc21abb96fe7a1b2ce2';exe='873e8d74871952db3d52f636c56b4649895def316f7c8bc33114ecedd23e68cb'};'0.9.12'=@{setup='d18aba2cb3677e518051f9860031b8ff0565bb696fa6b3a214f78fd86feaa77b';exe='7773772fa75b96633a6643ef1a82612c8384bb26d81b16f840af1215eeb19e10'}}
function Wait-Until($condition,[string]$reason,[int]$seconds=10){$deadline=[DateTime]::UtcNow.AddSeconds($seconds);do{[Windows.Forms.Application]::DoEvents();if(&$condition){return};Start-Sleep -Milliseconds 100}while([DateTime]::UtcNow -lt $deadline);throw $reason}
function Exec-Wait([string]$file,[string]$arg){$p=if($arg){Start-Process $file -ArgumentList $arg -PassThru}else{Start-Process $file -PassThru};try{if(!$p.WaitForExit(90000) -or $p.ExitCode){throw "Start/installer failed: $file"}}finally{$p.Dispose()}}
$fixture=[Windows.Forms.Form]::new();$fixture.Text='Clip synthetic test window';$fixture.ShowInTaskbar=$false;$fixture.Show();$fixture.Activate();[void][ClipResource]::SetForegroundWindow($fixture.Handle)
$pngFmt=[ClipResource]::RegisterClipboardFormatW('PNG');$exe=Join-Path $env:LOCALAPPDATA 'Programs/native/Clip Preview/Buffer.exe'
$arp='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\native.Clip.Preview_is1'
$registration=Join-Path $env:LOCALAPPDATA 'native/components/native.clip.path'
if($Order -match 'cand'){if(!(Test-Path $Candidate) -or $CandidateEngine -notmatch '^[a-fA-F0-9]{64}$' -or $CandidateSetup -notmatch '^[a-fA-F0-9]{64}$'){throw 'Missing pinned candidate'};$versions['candidate']=@{setup=$CandidateSetup;exe=$CandidateEngine}}
function Put-Text([string]$s){[ClipResource]::Put($fixture.Handle,[uint32[]]@(13),[byte[][]]@(,[Text.Encoding]::Unicode.GetBytes($s+"`0")))}
function Is-Foreground {return ([ClipResource]::Owner([ClipResource]::GetForegroundWindow()) -eq $app.Id)}
function Start-Resident {
 $script:app=Start-Process $exe -ArgumentList '--background' -PassThru
 Wait-Until {$app.Refresh();if($app.HasExited){throw "Resident exited $($app.ExitCode)"};[ClipResource]::Owner([ClipResource]::Controller()) -eq $app.Id } "Resident startup PID=$($app.Id) controller=$([ClipResource]::Controller()) owner=$([ClipResource]::Owner([ClipResource]::Controller()))" 30
 Write-Host "Resident installed $version PID=$($app.Id) controller=$([ClipResource]::Controller())"
}
function Sample-Resource([string]$phase){$app.Refresh();if($app.HasExited){throw "Unexpected resident exit during $phase"};$io=[ClipResource]::Io($app);$f=Get-Item (Join-Path $env:BUFFER_TEST_DIR 'history.dat') -ErrorAction SilentlyContinue; $tmp=Get-Item (Join-Path $env:BUFFER_TEST_DIR 'history.tmp') -ErrorAction SilentlyContinue;$wal=Get-Item (Join-Path $env:BUFFER_TEST_DIR 'history.wal') -ErrorAction SilentlyContinue;[void]$samples.Add([pscustomobject]@{phase=$phase;ms=$clock.Elapsed.TotalMilliseconds;pid=$app.Id;privateBytes=$app.PrivateMemorySize64;workingSetBytes=$app.WorkingSet64;peakWorkingSetBytes=$app.PeakWorkingSet64;cpuMs=$app.TotalProcessorTime.TotalMilliseconds;readBytes=$io.ReadBytes;writeBytes=$io.WriteBytes;otherBytes=$io.OtherBytes;historyBytes=([long]$f.Length+[long]$wal.Length);legacyBytes=[long]$f.Length;walBytes=[long]$wal.Length;historyMtime=if($wal){$wal.LastWriteTimeUtc.Ticks}elseif($f){$f.LastWriteTimeUtc.Ticks}else{0};tempBytes=if($tmp){$tmp.Length}else{0}})}
function Measure-Phase([string]$phase,[double]$seconds){Write-Host "$version $phase";$end=$clock.Elapsed.TotalSeconds+$seconds;do{Sample-Resource $phase;[Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 250}while($clock.Elapsed.TotalSeconds -lt $end);Sample-Resource $phase}
function Wait-Saved([string]$phase){$until=$clock.Elapsed.TotalSeconds+18;$stable=0;$last=$null;do{Sample-Resource $phase;$s=$samples[$samples.Count-1];$key="$($s.historyMtime):$($s.writeBytes):$($s.tempBytes)";if($key -eq $last -and $s.tempBytes -eq 0 -and $s.historyBytes -gt 0){$stable++}else{$stable=0};if($stable -ge 5){return};$last=$key;[Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 160}while($clock.Elapsed.TotalSeconds -lt $until);throw "No stable saved history during $phase"}
function Focus-App {Wait-Until {Is-Foreground} 'Expected actual Clip foreground'}
function Close-Panel {$shell.SendKeys('{ESC}');Start-Sleep -Milliseconds 300;if(Is-Foreground){$shell.SendKeys('{ESC}')};Wait-Until {!(Is-Foreground)} 'Resident panel did not hide';if($app.HasExited){throw 'Resident exited instead of hiding'}}
try {
 $shell=New-Object -ComObject WScript.Shell
 foreach($version in $(switch($Order){'99-12'{@('0.9.9','0.9.12')};'12-99'{@('0.9.12','0.9.9')};'12-cand'{@('0.9.12','candidate')};'cand-12'{@('candidate','0.9.12')}})){
  if(Test-Path $exe){throw 'Fixture has previous Native installation'}
  $env:BUFFER_TEST_DIR=Join-Path $env:RUNNER_TEMP "clip-resource-$version"
  if(Test-Path $env:BUFFER_TEST_DIR){throw 'Fixture not new'}
  $installer=Join-Path $env:RUNNER_TEMP "Clip-Preview-Setup-$version-x64.exe"
  if($version -eq 'candidate'){$installer=(Resolve-Path $Candidate).Path}else {Invoke-WebRequest "https://github.com/native-rs/clip/releases/download/v$version/Clip-Preview-Setup-$version-x64.exe" -OutFile $installer -TimeoutSec 90}
  if((Get-FileHash $installer -Algorithm SHA256).Hash -ine $versions[$version].setup){throw 'Wrong public installer'}
  Exec-Wait $installer '/silent'
  if((Get-FileHash $exe -Algorithm SHA256).Hash -ine $versions[$version].exe){throw 'Wrong installed PE'}
  $app=$null;$samples=[Collections.Generic.List[object]]::new();$historyInput=@();$verifiedSoFar=$false
  try {
   # Empty-ish, controlled text. No foreground clipboard belonging to a user.
   Put-Text "fixture startup $version"
   $clock=[Diagnostics.Stopwatch]::StartNew(); Start-Resident;Sample-Resource 'cold-ready';Wait-Saved 'cold-init';Measure-Phase 'idle-empty' 8
   # Screenshots often carry PNG plus an uncompressed DIB, and both are retained.
   foreach($frame in $frames){[ClipResource]::Put($fixture.Handle,[uint32[]]@($pngFmt,8),[byte[][]]@($frame.png,$frame.dib));$historyInput+=@{png=$frame.png.Length;dib=$frame.dib.Length};Measure-Phase 'image-capture' 1.0; Wait-Saved 'image-settle'}
   $lastOriginal=&$sha ([ClipResource]::Read($fixture.Handle,$pngFmt));if(!$lastOriginal){throw 'No original PNG bytes'}
   Measure-Phase 'idle-full-hidden' 8
   # Copies of small text while large screenshots remain in history expose full-file rewrites.
   for($i=0;$i -lt 10;$i++){Put-Text "fixture text update $i";Sample-Resource 'text-burst';Start-Sleep -Milliseconds 280;[Windows.Forms.Application]::DoEvents()}
   Wait-Saved 'text-settle';Measure-Phase 'idle-after-burst' 8
   if(Test-Path (Join-Path $env:BUFFER_TEST_DIR 'use-clip-win-v-v1')){throw 'Consent was silently created'}
   $fixture.Activate();[void][ClipResource]::SetForegroundWindow($fixture.Handle);Wait-Until {[ClipResource]::GetForegroundWindow() -eq $fixture.Handle} 'Fixture focus'
   $shell.SendKeys('^%v');Focus-App;Measure-Phase 'visible-history' 6;Close-Panel;Measure-Phase 'warm-hidden' 10
   if($version -eq 'candidate'){
      if(!(Test-Path (Join-Path $env:BUFFER_TEST_DIR 'history.wal'))){throw 'Expected committed candidate journal before crash'}
      # Hard kill only this disposable instance, not a user process or a mocked store.
      $app.Kill();$app.WaitForExit();$app.Dispose()
      $exclude=[ClipResource]::RegisterClipboardFormatW('ExcludeClipboardContentFromMonitorProcessing')
      [ClipResource]::Put($fixture.Handle,[uint32[]]@(13,$exclude),[byte[][]]@([Text.Encoding]::Unicode.GetBytes("not a history entry`0"),[BitConverter]::GetBytes([uint32]1)))
   }else{Exec-Wait $exe '--exit';Wait-Until {$app.HasExited} 'Clean exit';$app.Dispose()}
   # Existing encrypted history must load after a clean exit and remain useful.
   $clock.Restart();Start-Resident;Sample-Resource 'restart-ready';Wait-Saved 'restart-settle';Measure-Phase 'restart-hidden' 8
   $fixture.Activate();[void][ClipResource]::SetForegroundWindow($fixture.Handle);Wait-Until {[ClipResource]::GetForegroundWindow() -eq $fixture.Handle} 'Fixture focus before restore'
   $shell.SendKeys('^%v');Focus-App;Start-Sleep -Milliseconds 500
   if($version -eq 'candidate'){
     # All ten distinct small entries were committed by the burst; no original
     # image can masquerade as proof that the latest text survived a hard kill.
     for($i=0;$i -lt 10;$i++){
       if(!(Is-Foreground)){ $fixture.Activate();[void][ClipResource]::SetForegroundWindow($fixture.Handle);Wait-Until {[ClipResource]::GetForegroundWindow() -eq $fixture.Handle} 'Fixture focus for text restore';$shell.SendKeys('^%v');Focus-App }
       $shell.SendKeys('^f');$shell.SendKeys("fixture text update $i");Start-Sleep -Milliseconds 180;Focus-App;$shell.SendKeys('{ENTER}')
       Wait-Until {try{$raw=[ClipResource]::Read($fixture.Handle,13);$raw -and [Text.Encoding]::Unicode.GetString([byte[]]$raw).TrimEnd([char]0) -ceq "fixture text update $i"}catch{return $false}} "Hard-crash replay missing distinct text $i"
       Wait-Until {!(Is-Foreground)} 'Restore did not dismiss Clip'
     }
     $fixture.Activate();[void][ClipResource]::SetForegroundWindow($fixture.Handle);Wait-Until {[ClipResource]::GetForegroundWindow() -eq $fixture.Handle} 'Fixture focus after text replay';$shell.SendKeys('^%v');Focus-App;Start-Sleep -Milliseconds 500
   }
   [ClipResource]::Click([ClipResource]::GetForegroundWindow(),164,99);Start-Sleep -Milliseconds 1200;Focus-App
   [ClipResource]::Click([ClipResource]::GetForegroundWindow(),85,165)
   Wait-Until {try{$restored=&$sha ([ClipResource]::Read($fixture.Handle,$pngFmt));$restored -ceq $lastOriginal}catch{return $false}} 'Exact persisted original PNG not restored' 12
   if(Test-Path (Join-Path $env:BUFFER_TEST_DIR 'use-clip-win-v-v1')){throw 'Consent modified by independent shortcut'}
   [ordered]@{version=$version;sourceCommit=$env:GITHUB_SHA;hardCrashReplay=($version -eq 'candidate');order=$Order;host=(Get-CimInstance Win32_OperatingSystem).Caption;arch=[Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString();installer=$versions[$version].setup;engine=$versions[$version].exe;sourceImageBytes=$historyInput;consentUntouched=$true;persistedImage=$lastOriginal;restoredImage=(&$sha ([ClipResource]::Read($fixture.Handle,$pngFmt)));note='GetProcessIoCounters logical transfer, not physical disk or Task Manager private active WS'} | ConvertTo-Json -Depth 4 | Set-Content -Encoding utf8NoBOM (Join-Path $root "$version-proof.json")
   if($version -eq 'candidate'){
     # Exercise the actual synchronous IPC, not merely the writer unit test.
     # First prepare a real older-format baseline, reopen, then lock it while
     # a newer journal record is durable. The second process must return the
     # typed refusal and leave the original resident running.
     $p=Start-Process $exe -ArgumentList '--native-prepare-exit' -PassThru -Wait
     if($p.ExitCode){throw 'Initial prepare-exit handshake did not acknowledge'}
     Wait-Until {$app.HasExited} 'Initial acknowledged process exit' 25;$app.Dispose()
     $base=Join-Path $env:BUFFER_TEST_DIR 'history.dat';$walPath=Join-Path $env:BUFFER_TEST_DIR 'history.wal'
     if(!(Test-Path $base) -or (Test-Path $walPath)){throw 'Initial prepare-exit did not finalize legacy store'}
     $baseBefore=(Get-FileHash $base -Algorithm SHA256).Hash
     Start-Resident;Put-Text 'fixture lock retry latest';Measure-Phase 'lifecycle-write' 1.5;Wait-Saved 'lifecycle-settle'
     if(!(Test-Path $walPath)){throw 'Expected durable journal for blocked exit'}
     $lock=[IO.File]::Open($base,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
     try{
       $p=Start-Process $exe -ArgumentList '--native-prepare-exit' -PassThru -Wait
       if($p.ExitCode -ne 3 -or $app.HasExited){throw "Blocked finalizer must refuse and preserve resident, got $($p.ExitCode)"}
       if(!(Test-Path $walPath)){throw 'Blocked exit removed durable journal'}
     }finally{$lock.Dispose()}
     if((Get-FileHash $base -Algorithm SHA256).Hash -cne $baseBefore){throw 'Blocked exit changed original checkpoint'}
     $p=Start-Process $exe -ArgumentList '--native-prepare-exit' -PassThru -Wait
     if($p.ExitCode){throw 'Prepare-exit failed after unlock'}
     Wait-Until {$app.HasExited} 'Unlock/retry acknowledged process exit' 25
     if((Test-Path $walPath) -or (Get-FileHash $base -Algorithm SHA256).Hash -ceq $baseBefore){throw 'Unlock/retry failed to commit new checkpoint'}
     @{blockedExitCode=3;residentStayedAlive=$true;oldCheckpointUnchanged=$true;retryExitCode=0;newCheckpoint=(Get-FileHash $base -Algorithm SHA256).Hash} | ConvertTo-Json | Set-Content -Encoding utf8NoBOM (Join-Path $root 'candidate-prepare-exit-proof.json')
   }
   $verifiedSoFar=$true
  }finally{
   if($samples.Count){$samples | Export-Csv -Encoding utf8NoBOM -NoTypeInformation (Join-Path $root "$version-samples.csv")}
   if($app -and !$app.HasExited){Exec-Wait $exe '--exit';if(!$app.WaitForExit(15000)){throw 'Resident shutdown timeout'}}
   if(Test-Path $exe){Exec-Wait (Join-Path (Split-Path $exe) 'Uninstall.exe') '/silent'}
   Wait-Until {!(Test-Path $exe) -and !(Test-Path $arp) -and !(Test-Path $registration) -and !(Test-Path (Join-Path (Split-Path $exe) 'Uninstall.exe'))} 'Native asynchronous uninstall completed' 25
   Start-Sleep -Milliseconds 300
   if($version -eq 'candidate' -and $verifiedSoFar){
     $legacy=Join-Path $env:BUFFER_TEST_DIR 'history.dat';$sig=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($legacy),0,8)
     if($sig -cne 'BUFFER01' -or (Test-Path (Join-Path $env:BUFFER_TEST_DIR 'history.wal'))){throw 'Clean exit did not produce backwards-compatible checkpoint'}
     # Install the exact released old reader against the same history directory
     # after a cooperative exit; do not claim killed downgrade reads the WAL.
     $old=Join-Path $env:RUNNER_TEMP 'Clip-Preview-Setup-0.9.12-downgrade.exe'
     Invoke-WebRequest 'https://github.com/native-rs/clip/releases/download/v0.9.12/Clip-Preview-Setup-0.9.12-x64.exe' -OutFile $old -TimeoutSec 90
     if((Get-FileHash $old -Algorithm SHA256).Hash -ine $versions['0.9.12'].setup){throw 'Wrong legacy installer'}
     Exec-Wait $old '/silent'
     if((Get-FileHash $exe -Algorithm SHA256).Hash -ine $versions['0.9.12'].exe){throw 'Wrong loaded legacy executable'}
     try{
       $exclude=[ClipResource]::RegisterClipboardFormatW('ExcludeClipboardContentFromMonitorProcessing')
       [ClipResource]::Put($fixture.Handle,[uint32[]]@(13,$exclude),[byte[][]]@([Text.Encoding]::Unicode.GetBytes("not the earlier image`0"),[BitConverter]::GetBytes([uint32]1)))
       if([ClipResource]::Read($fixture.Handle,$pngFmt)){throw 'PNG must be absent before legacy restore'}
       Start-Resident;Start-Sleep -Milliseconds 900;$fixture.Activate();[void][ClipResource]::SetForegroundWindow($fixture.Handle);Wait-Until {[ClipResource]::GetForegroundWindow() -eq $fixture.Handle} 'Downgrade fixture focus';$shell.SendKeys('^%v');Focus-App;Start-Sleep -Milliseconds 500
       $shell.SendKeys('^f');$shell.SendKeys('fixture lock retry latest');Start-Sleep -Milliseconds 400;Focus-App;$shell.SendKeys('{ENTER}')
       Wait-Until {try{$raw=[ClipResource]::Read($fixture.Handle,13);$raw -and [Text.Encoding]::Unicode.GetString([byte[]]$raw).TrimEnd([char]0) -ceq 'fixture lock retry latest'}catch{return $false}} 'Released .9.12 reader did not restore newest checkpoint record' 12
       Wait-Until {!(Is-Foreground)} 'Legacy restore did not dismiss';$fixture.Activate();[void][ClipResource]::SetForegroundWindow($fixture.Handle);Wait-Until {[ClipResource]::GetForegroundWindow() -eq $fixture.Handle} 'Legacy fixture after text restore';$shell.SendKeys('^%v');Focus-App;Start-Sleep -Milliseconds 500
       [ClipResource]::Click([ClipResource]::GetForegroundWindow(),164,99);Start-Sleep -Milliseconds 1000;Focus-App;[ClipResource]::Click([ClipResource]::GetForegroundWindow(),85,165)
       Wait-Until {try{(&$sha ([ClipResource]::Read($fixture.Handle,$pngFmt))) -ceq $lastOriginal}catch{return $false}} 'Released .9.12 could not restore candidate checkpoint PNG' 12
       @{cooperativeExitLegacy=$true;newestTextRestored=$true;legacyExecutable=$versions['0.9.12'].exe;sourceImage=$lastOriginal;restoredImage=(&$sha ([ClipResource]::Read($fixture.Handle,$pngFmt)))}|ConvertTo-Json|Set-Content (Join-Path $root 'candidate-legacy-reader-proof.json')
     }finally{if(!$app.HasExited){Exec-Wait $exe '--exit';Wait-Until {$app.HasExited} 'Legacy process exit'};Exec-Wait (Join-Path (Split-Path $exe) 'Uninstall.exe') '/silent';Wait-Until {!(Test-Path $exe) -and !(Test-Path $arp) -and !(Test-Path $registration) -and !(Test-Path (Join-Path (Split-Path $exe) 'Uninstall.exe'))} 'Legacy uninstall cleanup' 25}
   }
  }
 }
}finally{$fixture.Dispose()}
