# Disposable Windows 11 CI only. Use Windows Settings' supported Scale menu.
# Do not use registry edits, synthetic WM_DPICHANGED or resize a screenshot.
[CmdletBinding()]
param([ValidateSet(100,150)][int]$Percent,[switch]$AllowKnownSettingsHost)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_OS -ne 'Windows') {
    throw 'Do not run the scale fixture on a personal desktop'
}
Add-Type -AssemblyName System.Windows.Forms,UIAutomationClient,UIAutomationTypes
if ([Windows.Forms.Screen]::AllScreens.Count -ne 1) {throw 'Expected one disposable monitor'}
$os=Get-CimInstance Win32_OperatingSystem
if ($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 22000) {throw 'Windows 11 client required'}
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class ClipScaleQA {
  [DllImport("user32.dll")] public static extern System.IntPtr SetThreadDpiAwarenessContext(System.IntPtr v);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(System.IntPtr h);
  [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] struct Mode {
    [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string device;
    public ushort spec,driver,size,extra; public uint fields;
    public int x,y; public uint orientation,fixedOutput;
    public short color,duplex,yres,tt,collate;
    [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string form;
    public ushort logPixels; public uint bits,width,height,flags,frequency,icmMethod,icmIntent,media,dither,reserved1,reserved2,panningWidth,panningHeight;
  }
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string device,int index,ref Mode mode);
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsExW(string device,ref Mode mode,System.IntPtr w,uint flags,System.IntPtr l);
  static Mode NewMode(){return new Mode{size=(ushort)Marshal.SizeOf<Mode>()};}
  public static string EnableTestResolution(){
    var current=NewMode(); if(!EnumDisplaySettingsW(null,-1,ref current))throw new System.Exception("No primary display mode");
    if(current.width>=1600&&current.height>=1000)return string.Format("Current resolution {0}x{1}",current.width,current.height);
    var list=new System.Collections.Generic.List<Mode>();var names=new System.Collections.Generic.HashSet<string>();
    for(int i=0;;i++){
      var m=NewMode();if(!EnumDisplaySettingsW(null,i,ref m))break;names.Add(m.width+"x"+m.height);
      if(m.width>=1280&&m.height>=900&&m.width<=2560&&m.height<=1600&&m.orientation==current.orientation&&m.bits==current.bits)list.Add(m);
    }
    // Ask only for a driver-advertised resolution, test first, then apply for
    // this disposable interactive session (no UPDATEREGISTRY / no driver install).
    list.Sort((a,b)=>{long x=System.Math.Abs((long)a.width-1920)+System.Math.Abs((long)a.height-1080);
      long y=System.Math.Abs((long)b.width-1920)+System.Math.Abs((long)b.height-1080);return x.CompareTo(y);});
    foreach(var item in list){var m=item;m.fields=0x80000|0x100000;
      if(ChangeDisplaySettingsExW(null,ref m,System.IntPtr.Zero,2,System.IntPtr.Zero)==0&&
         ChangeDisplaySettingsExW(null,ref m,System.IntPtr.Zero,0,System.IntPtr.Zero)==0){
        var applied=NewMode();EnumDisplaySettingsW(null,-1,ref applied);
        return string.Format("Actual session resolution {0}x{1}; driver advertised {2}",applied.width,applied.height,string.Join(", ",names));
      }
    }
    return string.Format("Driver exposes {0} (current {1}x{2}); no unsupported mode was forced",string.Join(", ",names),current.width,current.height);
  }
}
'@
$previous=[ClipScaleQA]::SetThreadDpiAwarenessContext([IntPtr](-4))
try {
  function Measure-Dpi {
    $f=[Windows.Forms.Form]::new()
    try {return [ClipScaleQA]::GetDpiForWindow($f.Handle)} finally {$f.Dispose()}
  }
  $wanted=[int]($Percent*96/100)
  # Use one physical monitor size for both test cases. At the 1024x768
  # factory resolution a startup overlay can occupy every visible pixel.
  # Never dismiss/click it or accept any system prompts. The mode is supplied
  # by the disposable VM's own driver, is session-only and verified separately.
  Write-Host ([ClipScaleQA]::EnableTestResolution());Start-Sleep -Seconds 2
  if ((Measure-Dpi) -eq $wanted) { Write-Host "Display is already at $Percent%";return }
  # Hosted Windows can delay Settings activation while a system startup
  # overlay is visible. Retry only the supported Settings URI, without clicking
  # or closing that overlay, forcing DPI through the registry, or weakening the
  # measured 144-DPI requirement. A replicate may classify only the exact
  # verified known system overlay as NOT TESTED; this never qualifies for DPI
  # or package coverage. All other failures remain hard.
  $p=$null
  for($try=1;$try -le 3 -and !$p;$try++){
    if((Measure-Dpi) -eq $wanted){Write-Host "Display now really at $Percent%";return}
    Write-Host "Request Windows Display Settings (attempt $try/3)"
    try { Start-Process 'ms-settings:display' } catch { Write-Warning "Settings URI activation failed: $_" }
    $deadline=(Get-Date).AddSeconds(30)
    do {
      Start-Sleep -Milliseconds 300
      $p=Get-Process SystemSettings -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne ([IntPtr]::Zero) | Select-Object -First 1
    } while(!$p -and (Get-Date) -lt $deadline)
  }
  if(!$p){
    if((Measure-Dpi) -eq $wanted){Write-Host "Display now really at $Percent%";return}
    # A passive diagnostic image only; no simulated product UI or input proof.
    try {
      Add-Type -AssemblyName System.Drawing
      $dir=(New-Item -ItemType Directory -Force target/win11-arm).FullName
      $bounds=[Windows.Forms.Screen]::PrimaryScreen.Bounds
      $image=[Drawing.Bitmap]::new($bounds.Width,$bounds.Height)
      try{
        $g=[Drawing.Graphics]::FromImage($image)
        try{$g.CopyFromScreen($bounds.Left,$bounds.Top,0,0,$bounds.Size)}finally{$g.Dispose()}
        $image.Save((Join-Path $dir 'settings-readiness-failure.png'),[Drawing.Imaging.ImageFormat]::Png)
      }finally{$image.Dispose()}
      [ordered]@{status='settings-unavailable-before-install';wantedDpi=$wanted;actualDpi=(Measure-Dpi);attempts=3;beforeProductLaunch=$true} |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'settings-readiness-failure.json') -Encoding utf8NoBOM
    } catch { Write-Warning "Settings diagnostic failed: $_" }
    if($AllowKnownSettingsHost){
      ./scripts/qa-win11-settings-host.ps1 -Scale $Percent
      return
    }
    throw 'Settings did not open on this runner after three supported activation attempts'
  }
  $deadline=(Get-Date).AddSeconds(30)
  $root=[Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
  $desc=[Windows.Automation.TreeScope]::Descendants
  $type=[Windows.Automation.AutomationElement]::ControlTypeProperty
  $combos=[Windows.Automation.PropertyCondition]::new($type,[Windows.Automation.ControlType]::ComboBox)
  do {
    $matches=@($root.FindAll($desc,$combos) | Where-Object {
      $_.Current.IsEnabled -and ($_.Current.AutomationId -match '(?i)Dpi|Scale' -or $_.Current.Name -match '(?i)\bscale\b|^\s*\d{2,3}\s*%')
    })
    if ($matches.Count -eq 1){break}
    Start-Sleep -Milliseconds 300
  } while ((Get-Date) -lt $deadline)
  if($matches.Count -ne 1){throw "No unique Scale selector in Windows Settings ($($matches.Count) matches); no changes made"}
  $matches[0].GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
  # WinUI can host the open flyout in a different top-level popup. Do not
  # inspect or click other processes, and never guess a drop-down index.
  $own=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,$p.Id)
  $desktop=[Windows.Automation.AutomationElement]::RootElement
  $deadline=(Get-Date).AddSeconds(9)
  $known=@()
  do {
    $choices=@()
    foreach($el in $desktop.FindAll($desc,$own)){
      try {
        $n=$el.Current.Name
        if(!$el.Current.IsEnabled -or $el.Current.IsOffscreen -or $n -notmatch '^\s*\d{2,3}\s*%'){continue}
        $known+=$n
        if($n -notmatch "^\s*$Percent\s*%"){continue}
        $candidate=$el
        for($level=0;$level -lt 3 -and $candidate -and $candidate.Current.ProcessId -eq $p.Id;$level++) {
          $pattern=$null
          if($candidate.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern,[ref]$pattern)){
            $choices+=@{key=($candidate.GetRuntimeId() -join '.');action=$pattern};break
          }
          $candidate=[Windows.Automation.TreeWalker]::RawViewWalker.GetParent($candidate)
        }
      } catch [Windows.Automation.ElementNotAvailableException] {continue}
    }
    $options=@($choices | Sort-Object -Property { $_.key } -Unique)
    if($options.Count -eq 1){break}
    Start-Sleep -Milliseconds 180
  } while ((Get-Date) -lt $deadline)
  if($options.Count -ne 1){throw "Scale option $Percent% is not uniquely selectable. Visible Windows Settings options: $(($known | Sort-Object -Unique) -join ', '); no changes made"}
  $options[0].action.Select()
  $deadline=(Get-Date).AddSeconds(12)
  do {Start-Sleep -Milliseconds 300; $actual=Measure-Dpi} while($actual -ne $wanted -and (Get-Date) -lt $deadline)
  if ($actual -ne $wanted){throw "Display is $actual DPI, not $wanted; do not report $Percent% coverage"}
  [void]$p.CloseMainWindow()
  Write-Host "Real Windows display scale: $actual DPI, $Percent%"
} finally {
  if($previous -ne [IntPtr]::Zero){[void][ClipScaleQA]::SetThreadDpiAwarenessContext($previous)}
}
