# Disposable Windows 11 CI only. Use Windows Settings' supported Scale menu.
# Do not use registry edits, synthetic WM_DPICHANGED or resize a screenshot.
[CmdletBinding()]
param([ValidateSet(100,150)][int]$Percent)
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
}
'@
$previous=[ClipScaleQA]::SetThreadDpiAwarenessContext([IntPtr](-4))
try {
  function Measure-Dpi {
    $f=[Windows.Forms.Form]::new()
    try {return [ClipScaleQA]::GetDpiForWindow($f.Handle)} finally {$f.Dispose()}
  }
  $wanted=[int]($Percent*96/100)
  if ((Measure-Dpi) -eq $wanted) { Write-Host "Display is already at $Percent%";return }
  Start-Process 'ms-settings:display'
  $deadline=(Get-Date).AddSeconds(30)
  do {
    Start-Sleep -Milliseconds 300
    $p=Get-Process SystemSettings -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne ([IntPtr]::Zero) | Select-Object -First 1
  } while(!$p -and (Get-Date) -lt $deadline)
  if(!$p){throw 'Settings did not open on this runner'}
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
