[CmdletBinding()]
param([string]$Version, [string]$SetupSha256, [string]$EngineSha256, [string]$Candidate='')
$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or
    $Version -notmatch '^\d+\.\d+\.\d+$' -or $SetupSha256 -notmatch '^[a-fA-F0-9]{64}$' -or $EngineSha256 -notmatch '^[a-fA-F0-9]{64}$') {
    throw 'Only a disposable hosted Windows runner and pinned release bytes are supported'
}
Add-Type -AssemblyName System.Drawing,System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ClipReleaseFrame {
  [StructLayout(LayoutKind.Sequential)] public struct Point {public int X,Y;}
  [StructLayout(LayoutKind.Sequential)] public struct Rect {public int L,T,R,B;}
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr win);
  [DllImport("user32.dll",SetLastError=true)] static extern bool OpenClipboard(IntPtr hwnd);
  [DllImport("user32.dll",SetLastError=true)] static extern bool CloseClipboard();
  [DllImport("user32.dll",SetLastError=true)] static extern bool EmptyClipboard();
  [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetClipboardData(uint fmt,IntPtr data);
  [DllImport("user32.dll",SetLastError=true)] static extern IntPtr GetClipboardData(uint fmt);
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern uint RegisterClipboardFormat(string fmt);
  [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr GlobalAlloc(uint flags,UIntPtr size);
  [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr GlobalLock(IntPtr h);
  [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr h);
  [DllImport("kernel32.dll")] static extern IntPtr GlobalFree(IntPtr h);
  [DllImport("kernel32.dll")] static extern UIntPtr GlobalSize(IntPtr h);
  [StructLayout(LayoutKind.Sequential)] struct Message { public IntPtr hwnd;public uint msg;public UIntPtr wp;public IntPtr lp;public uint time;public int x,y;public uint priv; }
  [DllImport("user32.dll")] static extern bool PeekMessageW(out Message msg,IntPtr h,uint min,uint max,uint remove);
  [DllImport("user32.dll")] static extern IntPtr GetOpenClipboardWindow();
  static void Open(IntPtr owner) {
    // When Clip empties our fixture clipboard, Windows can synchronously send
    // WM_DESTROYCLIPBOARD to this STA while Clip holds the clipboard open.
    // Pump incoming sent messages while retrying, not a blocking Thread.Sleep loop.
    int error=0;
    for(int i=0;i<60;i++){
      if(OpenClipboard(owner))return;
      error=Marshal.GetLastWin32Error();
      Message msg;PeekMessageW(out msg,owner,0,0,0);
      System.Threading.Thread.Sleep(35);
    }
    uint pid=0;GetWindowThreadProcessId(GetOpenClipboardWindow(),out pid);
    throw new System.ComponentModel.Win32Exception(error,"Clean Windows fixture clipboard unavailable; holder PID "+pid+"; Win32 "+error);
  }
  public static void Put(IntPtr owner,uint fmt,byte[] buffer) {
    if(fmt==0 || owner==IntPtr.Zero || buffer.Length==0) throw new ArgumentException();
    Open(owner);IntPtr mem=IntPtr.Zero;
    try {
      if(!EmptyClipboard()) throw new System.ComponentModel.Win32Exception();
      mem=GlobalAlloc(2,(UIntPtr)buffer.Length);
      if(mem==IntPtr.Zero) throw new OutOfMemoryException();
      var raw=GlobalLock(mem); if(raw==IntPtr.Zero)throw new System.ComponentModel.Win32Exception();
      try {Marshal.Copy(buffer,0,raw,buffer.Length);}finally{GlobalUnlock(mem);}
      if(SetClipboardData(fmt,mem)==IntPtr.Zero)throw new System.ComponentModel.Win32Exception();
      mem=IntPtr.Zero;
    }finally{if(mem!=IntPtr.Zero)GlobalFree(mem);CloseClipboard();}
  }
  public static byte[] Read(IntPtr owner,uint fmt) {
    Open(owner);try{var mem=GetClipboardData(fmt);if(mem==IntPtr.Zero)return null;
    ulong n=GlobalSize(mem).ToUInt64();if(n<8 || n>4194304)return null;var raw=GlobalLock(mem);if(raw==IntPtr.Zero)return null;
    try{var bytes=new byte[(int)n];Marshal.Copy(raw,bytes,0,bytes.Length);return bytes;}finally{GlobalUnlock(mem);}
    }finally{CloseClipboard();}
  }
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h,out Rect r);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h,ref Point p);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint dx,uint dy,uint button,UIntPtr extra);
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls,IntPtr title);
}
'@
function Await($condition,$why) {
  $until=[DateTime]::UtcNow.AddSeconds(12)
  do {[Windows.Forms.Application]::DoEvents(); if (& $condition) {return}; Start-Sleep -Milliseconds 100} while ([DateTime]::UtcNow -lt $until)
  throw "Timed out: $why"
}
function ExecWait($file,$arguments) {
  $p=if ($arguments) {Start-Process $file -ArgumentList $arguments -PassThru} else {Start-Process $file -PassThru}
  try {$null=$p.Handle; if (!$p.WaitForExit(90000) -or $p.ExitCode -ne 0) {throw "Process failed: $file"} } finally {$p.Dispose()}
}
function FixturePicture([bool]$warm) {
  # Synthetic artwork, never the clipboard of an existing profile.
  $im=[Drawing.Bitmap]::new(420,238)
  $g=[Drawing.Graphics]::FromImage($im)
  $bg=if($warm){[Drawing.Color]::FromArgb(238,213,167)}else{[Drawing.Color]::FromArgb(179,210,222)}
  $ink=if($warm){[Drawing.Color]::FromArgb(151,82,56)}else{[Drawing.Color]::FromArgb(44,91,111)}
  $pen=[Drawing.Pen]::new($ink,3); $bold=[Drawing.Pen]::new($ink,9)
  try {
    $g.Clear($bg);$g.SmoothingMode=[Drawing.Drawing2D.SmoothingMode]::AntiAlias
    if($warm){for($i=0;$i -lt 6;$i++) {$g.DrawEllipse($pen,85+10*$i,24+9*$i,260-20*$i,178-18*$i)}}
    else {for($i=0;$i -lt 5;$i++) {$g.DrawLine($pen,70,168-24*$i,350,68+14*$i)};$g.DrawLine($bold,70,189,350,189)}
    $stream=[IO.MemoryStream]::new()
    try {
      $im.Save($stream,[Drawing.Imaging.ImageFormat]::Png);$stream.Position=0
      [ClipReleaseFrame]::Put($fixture.Handle,$pngFmt,$stream.ToArray())
    }finally {$stream.Dispose()}
  }finally {$bold.Dispose();$pen.Dispose();$g.Dispose();$im.Dispose()}
  Start-Sleep -Milliseconds 650
}
function Panel {
  $h=[ClipReleaseFrame]::GetForegroundWindow(); [uint32]$ownerPid=0
  [void][ClipReleaseFrame]::GetWindowThreadProcessId($h,[ref]$ownerPid)
  if($ownerPid -eq $app.Id -and $h -ne [IntPtr]::Zero) {return $h}
  return [IntPtr]::Zero
}
function Bounds {
  $h=Panel; if($h -eq [IntPtr]::Zero){throw 'Clip is not foreground'}
  $pt=[ClipReleaseFrame+Point]::new();$r=[ClipReleaseFrame+Rect]::new()
  if(![ClipReleaseFrame]::ClientToScreen($h,[ref]$pt) -or ![ClipReleaseFrame]::GetClientRect($h,[ref]$r)){throw 'No Clip client rectangle'}
  return @{point=$pt;r=$r;scale=[ClipReleaseFrame]::GetDpiForWindow($h)/96.0}
}
function Frame {
  $b=Bounds; $bmp=[Drawing.Bitmap]::new($b.r.R,$b.r.B)
  $g=[Drawing.Graphics]::FromImage($bmp)
  try {$g.CopyFromScreen($b.point.X,$b.point.Y,0,0,$bmp.Size)}finally{$g.Dispose()}
  return $bmp
}
function Click-InPanel([int]$x,[int]$y) {
  $b=Bounds; if(![ClipReleaseFrame]::SetCursorPos($b.point.X+[int]($x*$b.scale),$b.point.Y+[int]($y*$b.scale))){throw 'No pointer'}
  Start-Sleep -Milliseconds 100
  [ClipReleaseFrame]::mouse_event(2,0,0,0,[UIntPtr]::Zero);[ClipReleaseFrame]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
  [void][ClipReleaseFrame]::SetCursorPos(4,4)
}
function SaveFrame($name) {
  $bmp=Frame
  try {$bmp.Save((Join-Path $out "$name.png"),[Drawing.Imaging.ImageFormat]::Png)}finally{$bmp.Dispose()}
}
$dir=Join-Path $env:LOCALAPPDATA 'Programs/native/Clip Preview'
$exe=Join-Path $dir 'Buffer.exe'
$env:BUFFER_TEST_DIR=Join-Path $env:RUNNER_TEMP 'clip-released-history'
$markers=Join-Path $env:LOCALAPPDATA 'native/components'
if((Test-Path $exe) -or (Test-Path $env:BUFFER_TEST_DIR) -or (Test-Path $markers)){throw 'This is not a clean standalone Windows fixture'}
$out=(New-Item -ItemType Directory -Force released-ui).FullName
$name="Clip-Preview-Setup-$Version-x64.exe"
$link="https://github.com/native-rs/clip/releases/download/v$Version/$name"
if($Candidate){$installer=(Resolve-Path -LiteralPath $Candidate).Path;$sourceKind='candidate';$link=$null}
else{$installer=Join-Path $env:RUNNER_TEMP $name;Invoke-WebRequest $link -OutFile $installer -TimeoutSec 90;$sourceKind='published-release'}
if((Get-FileHash $installer -Algorithm SHA256).Hash -ine $SetupSha256){throw 'Release download differs from expected digest'}
ExecWait $installer '/silent'
if((Get-FileHash $exe -Algorithm SHA256).Hash -ine $EngineSha256 -or (Get-Item $exe).VersionInfo.ProductVersion -ne $Version){throw 'Installed PE differs'}
try {
  $fixture=[Windows.Forms.Form]::new(); $fixture.Text='Схемы';$fixture.ShowInTaskbar=$false;$fixture.Show();$fixture.Activate();[void][ClipReleaseFrame]::SetForegroundWindow($fixture.Handle)
  $pngFmt=[ClipReleaseFrame]::RegisterClipboardFormat('PNG');
  $app=Start-Process $exe -ArgumentList '--background' -PassThru
  Write-Host "Started ordinary installed Buffer.exe PID=$($app.Id)"
  Await { if ($app.HasExited){throw "Installed process exited before controller, $($app.ExitCode)"}; [ClipReleaseFrame]::FindWindow('Buffer.Clipboard.Panel',[IntPtr]::Zero) -ne [IntPtr]::Zero } 'ordinary installed controller'
  Start-Sleep -Milliseconds 900
  [ClipReleaseFrame]::Put($fixture.Handle,13,[Text.Encoding]::Unicode.GetBytes("Проверить подписи к схеме`0"));Start-Sleep -Milliseconds 650
  FixturePicture $true;FixturePicture $false
  [ClipReleaseFrame]::Put($fixture.Handle,13,[Text.Encoding]::Unicode.GetBytes("Эскизы · второй корпус`0"));Start-Sleep -Milliseconds 650
  $open=Start-Process $exe -PassThru; if(!$open.WaitForExit(9000) -or $open.ExitCode){throw 'Opening existing panel failed'}
  Await { (Panel) -ne [IntPtr]::Zero } 'visible installed Clip'
  Start-Sleep -Milliseconds 1000
  SaveFrame 'history'
  Click-InPanel 164 99
  # Different source colours must occupy BOTH halves of the SAME row in the actual filter.
  Await {
    $bmp=Frame
    try {
      $scale=(Bounds).scale;$half=[int]($bmp.Width/2);$coolLeft=0;$warmRight=0
      for($y=[int](133*$scale);$y -lt [int](213*$scale);$y+=4) {
        for($x=8;$x -lt $bmp.Width-8;$x+=4) {
          $p=$bmp.GetPixel($x,$y)
          if($x -lt $half -and [Math]::Abs($p.R-179) -le 3 -and [Math]::Abs($p.G-210) -le 3 -and [Math]::Abs($p.B-222) -le 3){$coolLeft++}
          if($x -ge $half -and [Math]::Abs($p.R-238) -le 3 -and [Math]::Abs($p.G-213) -le 3 -and [Math]::Abs($p.B-167) -le 3){$warmRight++}
        }
      }; return $coolLeft -gt 40 -and $warmRight -gt 40
    } finally {$bmp.Dispose()}
  } 'two decoded previews side by side'
  SaveFrame 'images'
  $keys=New-Object -ComObject WScript.Shell
  if ((Panel) -eq [IntPtr]::Zero) {throw 'Lost foreground before keyboard selection'}
  # The arrow enters the second grid column; Enter must restore its original PNG.
  $keys.SendKeys('{UP}'); Start-Sleep -Milliseconds 160; $keys.SendKeys('{RIGHT}'); Start-Sleep -Milliseconds 220; $keys.SendKeys('{ENTER}')
  Await {
    $raw=[ClipReleaseFrame]::Read($fixture.Handle,$pngFmt)
    if($null -eq $raw){return $false}
    $png=[IO.MemoryStream]::new($raw);$im=[Drawing.Bitmap]::new($png)
    try {$p=$im.GetPixel(2,2); return $im.Width -eq 420 -and $im.Height -eq 238 -and $p.R -eq 238 -and $p.G -eq 213 -and $p.B -eq 167} finally {$im.Dispose();$png.Dispose()}
  } 'second picture actually restored by Right/Enter'
  . "$PSScriptRoot/qa-full-thumbnails.ps1"
  $full=@(Test-FullThumbnails)
  @{version=$Version;source=$sourceKind;asset=$link;setup=$SetupSha256;installedExe=$EngineSha256;runtime=(Get-ComputerInfo -Property OsName).OsName;standalone=$true;realClipboardFixture=$true;twoColumnsAndArrowRestore=$true;fullPreview=$full} | ConvertTo-Json | Set-Content (Join-Path $out 'evidence.json') -Encoding utf8NoBOM
} finally {
  if(Test-Path $exe){ExecWait $exe '--exit'}
  if($app){[void]$app.WaitForExit(7000)}
  if($fixture){$fixture.Dispose()}
  if(Test-Path "$dir/Uninstall.exe"){ExecWait "$dir/Uninstall.exe" '/silent'}
}
