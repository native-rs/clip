# Candidate verification only. Do not run this on a user workstation.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$NativeSetup,
    [Parameter(Mandatory)][string]$PriorSetup,
    [Parameter(Mandatory)][string]$SdkRevision
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or !$env:RUNNER_TEMP) {
    throw 'This pilot may run only on a disposable GitHub-hosted desktop.'
}
$expectedSdk = '6ea46237316e0280f25d5ad70cd5cfb167760852'
if ($SdkRevision -cne $expectedSdk) { throw 'SDK revision did not match the reviewed V3 pin.' }
$setupExe = (Resolve-Path -LiteralPath $NativeSetup).Path
$priorExe = (Resolve-Path -LiteralPath $PriorSetup).Path
$priorVersion = '0.9.4'
$priorDigest = '6671e41bc7a2a25f42d2528c834b55be59412810c3d9c68db1f7e0cbe33a4457'
if ((Get-FileHash -LiteralPath $priorExe -Algorithm SHA256).Hash -ine $priorDigest) {
    throw 'The downloaded historical Preview does not match the pinned official digest.'
}

Set-Location (Split-Path -Parent $PSScriptRoot)
$repo = (Get-Location).Path
$name = 'Clip'
$id = 'native.clip'
$leaf = 'Buffer.exe'
$relativeInstall = 'native\Clip Preview'
$expectedArp = 'native.Clip.Preview_is1'
$legacyArp = 'Buffer.Clipboard_is1'
$version = (Select-String -Path Cargo.toml -Pattern '^version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"').Matches[0].Groups[1].Value
if (!$version) { throw 'Missing app version' }
$uninstallBase = 'Software\Microsoft\Windows\CurrentVersion\Uninstall'
function Has-Arp([string]$KeyName) {
    foreach ($hive in [Microsoft.Win32.RegistryHive]::CurrentUser,[Microsoft.Win32.RegistryHive]::LocalMachine) {
        foreach ($view in [Microsoft.Win32.RegistryView]::Registry64,[Microsoft.Win32.RegistryView]::Registry32) {
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive,$view)
            try {
                $check = $base.OpenSubKey("$uninstallBase\$KeyName",$false)
                if ($check) { $check.Dispose(); return $true }
            } finally { $base.Dispose() }
        }
    }
    return $false
}
if ((Has-Arp $legacyArp) -or (Has-Arp $expectedArp) -or (Get-Process ([IO.Path]::GetFileNameWithoutExtension($leaf)) -ErrorAction SilentlyContinue)) {
    throw 'An installed stable Inno, SDK Preview, or already running app was detected. No takeover or parallel install allowed.'
}
$catalogFile = Join-Path $env:LOCALAPPDATA "native\components\$id.path"
foreach ($path in @(
    $catalogFile,
    (Join-Path $env:LOCALAPPDATA 'Programs\Buffer\Buffer.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\native\Clip Preview\Buffer.exe')
)) {
    if (Test-Path -LiteralPath $path) { throw "Existing component state refused: $path" }
}
$arp = "HKCU:\$uninstallBase\$expectedArp"
$runKey = 'Software\Microsoft\Windows\CurrentVersion\Run'
function Buffer-Startup {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($runKey,$false)
    if ($null -eq $key) { return $false }
    try {
        # Missing values are normal; a present value must be refused even if it is empty.
        # Registry access errors are not interpreted as absence.
        return $key.GetValueNames() -contains 'Buffer'
    } finally { $key.Dispose() }
}
if (Buffer-Startup) { throw 'Existing Clip startup entry; this is not a clean pilot desktop.' }
$recipe = Get-Content setup.json -Raw -Encoding utf8 | ConvertFrom-Json
if ($recipe.id -cne $id -or $recipe.name -cne $name -or $recipe.display -cne "$name Preview" -or
    $recipe.exe -cne $leaf -or $recipe.dir -cne $relativeInstall -or $recipe.arp -cne $expectedArp -or
    (@($recipe.register) -join '|') -cne '--native-register') {
    throw 'Preview identity/registration changed. Review the migration first.'
}
foreach ($unsafeField in 'commands','unregister','keep') {
    if ($recipe.PSObject.Properties.Name -contains $unsafeField) { throw "Unexpected recipe field: $unsafeField" }
}
foreach ($field in 'registry','keys','links','patient','obsolete') {
    if ($recipe.PSObject.Properties.Name -contains $field) { throw "Unexpected Clip recipe field: $field" }
}
$recipe.version = $version
$work = Join-Path $env:RUNNER_TEMP ('native-v3-pilot-' + [Guid]::NewGuid().ToString('N'))
$profile = Join-Path $work 'local'
$roaming = Join-Path $work 'roaming'
$stage = Join-Path $work 'payload'
$evidence = Join-Path $repo 'setup-v3-evidence'
$target = Join-Path $profile "Programs\$relativeInstall"
$appPath = Join-Path $target $leaf
$shortcut = Join-Path $roaming "Microsoft\Windows\Start Menu\Programs\native.\$name Preview.lnk"
$marker = Join-Path $profile "native\components\$id.path"
$oldLocal = $env:LOCALAPPDATA
$oldRoaming = $env:APPDATA
$oldBuffer = $env:BUFFER_TEST_DIR
$null = New-Item -ItemType Directory -Path $work
$null = New-Item -ItemType Directory -Path $profile,$roaming,$stage
$null = New-Item -ItemType Directory -Path $evidence -Force

Add-Type -AssemblyName System.Drawing,System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SetupPilotWindow {
  [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left,Top,Right,Bottom; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Rect r);
  [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd,int id);
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr SendMessageTimeout(
      IntPtr h,uint msg,IntPtr wp,IntPtr lp,uint flags,uint timeout,out IntPtr result);
  public static void Click(IntPtr hwnd,int id) {
    IntPtr result; IntPtr child=GetDlgItem(hwnd,id);
    if(child==IntPtr.Zero || !IsWindowVisible(child) ||
        SendMessageTimeout(child,0xF5,IntPtr.Zero,IntPtr.Zero,2,4000,out result)==IntPtr.Zero)
      throw new InvalidOperationException("No responding actual installer button");
  }
  public static int Check(IntPtr hwnd,int id) {
    IntPtr result; IntPtr child=GetDlgItem(hwnd,id);
    if(child==IntPtr.Zero || SendMessageTimeout(child,0xF0,IntPtr.Zero,IntPtr.Zero,2,4000,out result)==IntPtr.Zero)
      throw new InvalidOperationException("No actual installer checkbox");
    return result.ToInt32();
  }
  public static string Text(IntPtr hwnd,int id) {
    IntPtr result; IntPtr child=GetDlgItem(hwnd,id); IntPtr mem=Marshal.AllocHGlobal(4096);
    try {
      if(child==IntPtr.Zero || SendMessageTimeout(child,0xD,(IntPtr)2048,mem,2,4000,out result)==IntPtr.Zero)
        throw new InvalidOperationException("No actual installer control");
      return Marshal.PtrToStringUni(mem,result.ToInt32());
    } finally { Marshal.FreeHGlobal(mem); }
  }
}
'@
[void][SetupPilotWindow]::SetProcessDPIAware()
function Wait-For([scriptblock]$Predicate,[string]$Failure,[int]$Seconds=20) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $value = & $Predicate
        if ($value) { return $value }
        Start-Sleep -Milliseconds 100
    } while ($clock.Elapsed.TotalSeconds -lt $Seconds)
    throw $Failure
}
function Wait-Window($Process,[string]$Expected) {
    Wait-For {
        $Process.Refresh()
        if ($Process.HasExited) { throw "Process ended before opening its window: $($Process.ExitCode)" }
        $h = $Process.MainWindowHandle
        if ($h -and [SetupPilotWindow]::IsWindowVisible($h) -and $Process.MainWindowTitle -eq $Expected) { $h }
    } "No owned visible window '$Expected'"
}
function Focus-Owned([IntPtr]$H) {
    $null = Wait-For { [void][SetupPilotWindow]::SetForegroundWindow($H); [SetupPilotWindow]::GetForegroundWindow() -eq $H } 'Pilot window is not foreground'
}
function Capture-Owned([IntPtr]$H,[string]$Frame) {
    Focus-Owned $H
    Start-Sleep -Milliseconds 200
    if ([SetupPilotWindow]::GetForegroundWindow() -ne $H) { throw 'Pilot capture lost focus' }
    $r = New-Object SetupPilotWindow+Rect
    if (![SetupPilotWindow]::GetWindowRect($H,[ref]$r)) { throw 'No bounds for capture' }
    $b = [Drawing.Bitmap]::new(($r.Right-$r.Left),($r.Bottom-$r.Top))
    $g = [Drawing.Graphics]::FromImage($b)
    try {
        $g.CopyFromScreen($r.Left,$r.Top,0,0,$b.Size)
        $b.Save((Join-Path $evidence "$Frame.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $g.Dispose(); $b.Dispose() }
}
function Wait-Exit($Process,[string]$What,[int]$Milliseconds=120000) {
    $null = $Process.Handle
    if (!$Process.WaitForExit($Milliseconds) -or $Process.ExitCode -ne 0) { throw "$What failed" }
}
function Invoke-Owned([string]$File,[string[]]$Arguments,[string]$What) {
    $p = if ($Arguments.Count) { Start-Process -FilePath $File -ArgumentList $Arguments -PassThru }
    else { Start-Process -FilePath $File -PassThru }
    try { Wait-Exit $p $What }
    finally { if (!$p.HasExited) { $p.Kill() } }
}
function Pack-Fixture([string]$Manifest,[string]$Payload,[string]$Output) {
    # native-setup is a GUI-subsystem executable, also when invoked as a packer.
    # Wait for this exact invocation before checking its output or deleting scratch.
    $start = [Diagnostics.ProcessStartInfo]::new($setupExe)
    $start.UseShellExecute = $false
    foreach ($arg in @('pack','--manifest',$Manifest,'--payload',$Payload,'--out',$Output,'--program',$setupExe,'--level','5')) {
        $start.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        if (!$process.WaitForExit(120000)) { throw 'V3 package tool did not finish in 120 seconds' }
        if ($process.ExitCode -ne 0) { throw "V3 package tool exited with code $($process.ExitCode)" }
        if (!(Test-Path -LiteralPath $Output -PathType Leaf)) { throw 'V3 package tool created no installer' }
    } finally {
        if (!$process.HasExited) { $process.Kill(); $null = $process.WaitForExit(5000) }
        $process.Dispose()
    }
}
function Sha256([string]$File) { (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant() }
function Same-Path([string]$A,[string]$B) {
    [string]::Equals([IO.Path]::GetFullPath($A),[IO.Path]::GetFullPath($B),[StringComparison]::OrdinalIgnoreCase)
}
function Installed-App {
    Get-Process ([IO.Path]::GetFileNameWithoutExtension($leaf)) -ErrorAction SilentlyContinue |
        Where-Object Path -eq $appPath
}
function Assert-Installed([string]$ExpectedSha) {
    if (!(Test-Path -LiteralPath $appPath -PathType Leaf) -or (Sha256 $appPath) -ne $ExpectedSha) {
        throw 'Installed binary is not the built fixture'
    }
    $present = Get-ItemProperty -LiteralPath $arp
    if ($present.DisplayVersion -cne $version -or !(Same-Path $present.InstallLocation $target)) {
        throw 'Wrong registered version or install location'
    }
    if (!(Same-Path (Get-Content -LiteralPath $marker -Raw -Encoding utf8) $appPath) -or !(Test-Path -LiteralPath $shortcut)) {
        throw 'Exact Catalog binding or Start menu shortcut missing'
    }
    $shell = New-Object -ComObject WScript.Shell
    if (!(Same-Path ($shell.CreateShortcut($shortcut).TargetPath) $appPath)) {
        throw 'Start menu shortcut points to a different copy'
    }
    if (Buffer-Startup) { throw 'SDK must not add Clip to Windows startup' }
}
$dialog = $null
$sample = $null
$uninstall = Join-Path $target 'Uninstall.exe'
$pilotName = "$name-Setup-v3-diagnostic-$version-x64.exe"
$asset = Join-Path $work $pilotName
$details = [ordered]@{
    result='not passed'; sdk_pin=$expectedSdk; source_commit=(git rev-parse HEAD)
    product=$name; version=$version; channel='existing SDK Preview identities'
    installer_delivery='test scratch only; no release or downloadable setup'
    scope='clean GUI install, same-version silent repair, installed application smoke, official Preview upgrade, silent uninstall; not Inno migration'
    historical_preview=@{ version=$priorVersion; sha256=$priorDigest; tested=$false }
}
try {
    $env:LOCALAPPDATA = $profile
    $env:APPDATA = $roaming
    $env:BUFFER_TEST_DIR = Join-Path $profile 'Buffer'
    $null = New-Item -ItemType Directory -Path $env:BUFFER_TEST_DIR
    $sourceBinary = Join-Path $repo 'target\release\rust-clipboard.exe'
    if (!(Test-Path -LiteralPath $sourceBinary -PathType Leaf)) { throw 'The Windows app was not built' }
    $binaryHash = Sha256 $sourceBinary
    Copy-Item -LiteralPath $sourceBinary -Destination (Join-Path $stage $leaf)
    Copy-Item -LiteralPath 'vendor/native-desktop/LICENSE' -Destination (Join-Path $stage 'gpui-apache.txt')
    Copy-Item -LiteralPath 'assets/Inter-OFL.txt' -Destination (Join-Path $stage 'Inter-LICENSE.txt')
    $manifestPath = Join-Path $work 'setup.json'
    [IO.File]::WriteAllText($manifestPath,($recipe | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
    Pack-Fixture $manifestPath $stage $asset
    $details.sha256 = @{ sdk_program=(Sha256 $setupExe); payload_exe=$binaryHash; installer=(Sha256 $asset); manifest=(Sha256 $manifestPath) }

    $dialog = Start-Process $asset -PassThru
    $h = Wait-Window $dialog "native. / Установка $name"
    if ([SetupPilotWindow]::Text($h,111) -cne "Установить ${name}?" -or [SetupPilotWindow]::Text($h,121) -cne $version -or
        [SetupPilotWindow]::Check($h,101) -ne 0) { throw 'Unexpected confirmation details or launch defaults' }
    if (Has-Arp $expectedArp) { throw 'Opening the dialog registered an installation' }
    Capture-Owned $h '01-fresh-confirmation'
    [SetupPilotWindow]::Click($h,2)
    Wait-Exit $dialog 'Cancel before install' 10000
    if ((Has-Arp $expectedArp) -or (Test-Path -LiteralPath $target) -or (Test-Path -LiteralPath $marker)) {
        throw 'Cancellation created install state'
    }

    $dialog = Start-Process $asset -PassThru
    $h = Wait-Window $dialog "native. / Установка $name"
    Focus-Owned $h
    [SetupPilotWindow]::Click($h,1)
    $null = Wait-For { [SetupPilotWindow]::Text($h,111) -ceq 'Готово' } 'Actual V3 install did not complete'
    Assert-Installed $binaryHash
    if (Installed-App) { throw 'Installer opened app without consent' }
    Capture-Owned $h '02-installed'
    [SetupPilotWindow]::Click($h,2)
    Wait-Exit $dialog 'Close successful install' 10000

    $userFile = Join-Path $target 'user-retained.txt'
    [IO.File]::WriteAllText($userFile,'retain this')
    $flag = Join-Path $env:BUFFER_TEST_DIR 'keep-system-win-v'
    if (Test-Path -LiteralPath $flag) { throw 'Clean setup mutated the Win+V profile' }
    [IO.File]::WriteAllText($flag,'keep Windows clipboard')
    [IO.File]::WriteAllBytes((Join-Path $env:BUFFER_TEST_DIR 'pilot-history-sentinel.bin'),[byte[]](3,1,7))
    $dialog = Start-Process $asset -PassThru
    $h = Wait-Window $dialog "native. / Обновление $name"
    if ([SetupPilotWindow]::Text($h,1) -cne 'Обновить' -or [SetupPilotWindow]::Check($h,101) -ne 0) { throw 'Unexpected repair confirmation' }
    Capture-Owned $h '03-same-version-repair'
    [SetupPilotWindow]::Click($h,2)
    Wait-Exit $dialog 'Cancel repair prompt' 10000
    Invoke-Owned $asset @('/VERYSILENT','/NORESTART') 'Same-version silent SDK repair'
    Assert-Installed $binaryHash
    if ((Get-Content -LiteralPath $userFile -Raw) -cne 'retain this' -or (Installed-App)) {
        throw 'Repair unexpectedly changed user data or launched the application'
    }
    if (((Get-Content -LiteralPath $flag -Raw) -cne 'keep Windows clipboard' -or (([IO.File]::ReadAllBytes((Join-Path $env:BUFFER_TEST_DIR 'pilot-history-sentinel.bin')) -join ',') -cne '3,1,7'))) { throw 'Repair changed the existing Win+V preference' }
    $sample = Start-Process -FilePath $appPath -ArgumentList '--preview' -PassThru
    $null = Wait-For {
        $sample.Refresh()
        if ($sample.HasExited) { throw 'Installed Clip exited before showing its sample panel' }
        $sample.Responding -and [SetupPilotWindow]::IsWindowVisible($sample.MainWindowHandle)
    } 'Real installed Clip sample panel did not open'
    Capture-Owned $sample.MainWindowHandle '04-actual-clip-panel'
    foreach ($app in @(Installed-App)) {
        [void]$app.CloseMainWindow()
        if (!$app.WaitForExit(8000)) { $app.Kill(); $app.WaitForExit() }
    }
    Invoke-Owned $uninstall @('/silent') 'Quiet SDK removal'
    $null = Wait-For { !(Test-Path -LiteralPath $uninstall) } 'The owned temp uninstaller did not finish releasing the installation'
    if ((Has-Arp $expectedArp) -or (Test-Path -LiteralPath $appPath) -or (Test-Path -LiteralPath $shortcut) -or
        (Get-Content -LiteralPath $userFile -Raw) -cne 'retain this') { throw 'Remove failed or changed user data' }
    if (((Get-Content -LiteralPath $flag -Raw) -cne 'keep Windows clipboard' -or (([IO.File]::ReadAllBytes((Join-Path $env:BUFFER_TEST_DIR 'pilot-history-sentinel.bin')) -join ',') -cne '3,1,7')) -or (Buffer-Startup)) {
        throw 'Removal affected the existing hotkey preference or startup state'
    }
    # A second scenario seeds one exact old official SDK Preview after the V3 test
    # installation has been removed. This is not a sibling or Inno profile migration.
    Invoke-Owned $priorExe @('/silent') "Seed official $name Preview $priorVersion"
    $earlier = Get-ItemProperty -LiteralPath $arp
    if ($earlier.DisplayVersion -cne $priorVersion -or !(Same-Path $earlier.InstallLocation $target) -or
        !(Test-Path -LiteralPath $appPath -PathType Leaf) -or (Installed-App) -or (Has-Arp $legacyArp)) {
        throw 'Prior official SDK Preview did not seed its exact own identity cleanly'
    }
    # The existing private profile has been kept across the initial remove and prior install.
    $dialog = Start-Process $asset -PassThru
    $h = Wait-Window $dialog "native. / Обновление $name"
    if ([SetupPilotWindow]::Text($h,111) -cne "Обновить ${name}?" -or
        [SetupPilotWindow]::Text($h,121) -cne "$priorVersion → $version" -or [SetupPilotWindow]::Check($h,101) -ne 0) {
        throw 'The installer did not present the actual older Preview version or launch defaults'
    }
    Capture-Owned $h '05-actual-preview-upgrade'
    [SetupPilotWindow]::Click($h,1)
    $null = Wait-For { [SetupPilotWindow]::Text($h,111) -ceq 'Готово' } 'Actual Preview upgrade did not complete'
    Assert-Installed $binaryHash
    if ((Get-Content -LiteralPath $userFile -Raw) -cne 'retain this' -or
        ((Get-Content -LiteralPath $flag -Raw) -cne 'keep Windows clipboard' -or (([IO.File]::ReadAllBytes((Join-Path $env:BUFFER_TEST_DIR 'pilot-history-sentinel.bin')) -join ',') -cne '3,1,7')) -or (Installed-App)) {
        throw 'Preview upgrade changed retained data or unexpectedly launched the app'
    }
    Capture-Owned $h '06-actual-preview-upgraded'
    [SetupPilotWindow]::Click($h,2)
    Wait-Exit $dialog 'Close successful upgrade' 10000
    Invoke-Owned $uninstall @('/silent') 'Quiet SDK removal after actual upgrade'
    $null = Wait-For { !(Test-Path -LiteralPath $uninstall) } 'The owned temp uninstaller did not finish releasing the installation'
    if ((Has-Arp $expectedArp) -or (Test-Path -LiteralPath $appPath) -or (Test-Path -LiteralPath $shortcut) -or
        (Get-Content -LiteralPath $userFile -Raw) -cne 'retain this' -or
        ((Get-Content -LiteralPath $flag -Raw) -cne 'keep Windows clipboard' -or (([IO.File]::ReadAllBytes((Join-Path $env:BUFFER_TEST_DIR 'pilot-history-sentinel.bin')) -join ',') -cne '3,1,7'))) {
        throw 'Removal after actual upgrade did not preserve the retained state'
    }
    if (Has-Arp $legacyArp) { throw 'Inno identity unexpectedly changed' }
    $details.historical_preview.tested = $true
    $details.catalog_binding_lingers_after_remove = Test-Path -LiteralPath $marker
    $details.result = 'passed'
} catch {
    $details.error = $_.Exception.Message
    throw
} finally {
    $details | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $evidence 'receipt.json') -Encoding utf8
    if ($dialog -and !$dialog.HasExited) { $dialog.Kill() }
    if ($sample -and !$sample.HasExited) { $sample.Kill() }
    foreach ($app in @(Installed-App)) { if (!$app.HasExited) { $app.Kill() } }
    # The runner is disposable. Only attempt the fixture's own uninstall, never the Inno one.
    if (Test-Path -LiteralPath $uninstall -PathType Leaf) {
        try {
            $properties = Get-ItemProperty -LiteralPath $arp -ErrorAction SilentlyContinue
            if ($properties -and (Same-Path $properties.InstallLocation $target)) {
                Invoke-Owned $uninstall @('/silent') 'Clean fixture after failure'
            }
        } catch { Write-Warning $_ }
    }
    $env:BUFFER_TEST_DIR = $oldBuffer
    $env:LOCALAPPDATA = $oldLocal
    $env:APPDATA = $oldRoaming
    # In-flight SDK temp uninstaller clean-up can still be releasing a file.
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
