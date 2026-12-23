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
  $optionType=[Windows.Automation.PropertyCondition]::new($type,[Windows.Automation.ControlType]::ListItem)
  $deadline=(Get-Date).AddSeconds(8)
  do {
    $items=@($root.FindAll($desc,$optionType) | Where-Object {$_.Current.IsEnabled -and $_.Current.Name -match "^\s*$Percent\s*%"})
    if ($items.Count -eq 1){break}
    Start-Sleep -Milliseconds 200
  } while ((Get-Date) -lt $deadline)
  if($items.Count -ne 1){throw "Scale option $Percent% unavailable; no changes made"}
  $items[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
  $deadline=(Get-Date).AddSeconds(12)
  do {Start-Sleep -Milliseconds 300; $actual=Measure-Dpi} while($actual -ne $wanted -and (Get-Date) -lt $deadline)
  if ($actual -ne $wanted){throw "Display is $actual DPI, not $wanted; do not report $Percent% coverage"}
  [void]$p.CloseMainWindow()
  Write-Host "Real Windows display scale: $actual DPI, $Percent%"
} finally {
  if($previous -ne [IntPtr]::Zero){[void][ClipScaleQA]::SetThreadDpiAwarenessContext($previous)}
}
