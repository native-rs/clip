[CmdletBinding()]
param([string]$OutputDirectory = 'upgrade-evidence')
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REF -ne 'refs/heads/qa/clip-096-upgrade-asset-replay') {
    throw 'Uses disposable Windows desktop and synthetic clipboard and must run only on the exact GitHub-hosted QA branch'
}
if ($env:BUFFER_TEST_DIR) { throw 'Fixture must use the real installed app profile, not a test override' }
$versionOld = '0.9.5'
$versionNew = '0.9.6'
$arpRoot = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$clipProfile = Join-Path $env:LOCALAPPDATA 'Buffer'
$history = Join-Path $clipProfile 'history.dat'
$keepWindowsWinV = Join-Path $clipProfile 'keep-system-win-v'
$marker = Join-Path $env:LOCALAPPDATA 'native/components/native.clip.path'
$root = (New-Item -ItemType Directory -Force $OutputDirectory).FullName
$download = (New-Item -ItemType Directory -Force (Join-Path $env:RUNNER_TEMP 'clip-published-095')).FullName
$specs = @(
    [pscustomobject]@{
        Id='inno'; OtherArp='native.Clip.Preview_is1'; Arp='Buffer.Clipboard_is1'; folder='Programs\Buffer';
        Old='Clip-Setup-0.9.5.exe'; OldSha='7ba2386e423d87ffb7c4f827a4489baf58e3b141708491ecc19009ec3352ad2c';
        New='dist/Clip-Setup-0.9.6.exe'; NewSha='b4ceb15c4d1b6a27bdceb8e18d4ee1df4ac46fc734c1e6777040f38eb6353fa7'; Uninstall='unins000.exe'; Flags=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NORESTARTAPPLICATIONS')
    },
    [pscustomobject]@{
        Id='native-preview'; OtherArp='Buffer.Clipboard_is1'; Arp='native.Clip.Preview_is1'; folder='Programs\native\Clip Preview';
        Old='Clip-Preview-Setup-0.9.5-x64.exe'; OldSha='7b6c78158c5c044599c8d2354bc894caa5385ec43ce174ef910d0411e1f98db5';
        New='dist/packages/Clip-Preview-Setup-0.9.6-x64.exe'; NewSha='9b50ab1d5a89c74799aa73471bcf407e367da91f6050f662b84a5b23e8592b9d'; Uninstall='Uninstall.exe'; Flags=@('/silent')
    }
)
function Has-ClipStartup {
    $run = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run')
    if (!$run) { return $false }
    try { return $null -ne $run.GetValue('Buffer',$null) } finally { $run.Dispose() }
}
foreach ($s in $specs) {
    $old = Join-Path $download $s.Old
    $url = "https://github.com/native-rs/clip/releases/download/v$versionOld/$($s.Old)"
    Invoke-WebRequest $url -OutFile $old
    if ((Get-FileHash $old -Algorithm SHA256).Hash -ne $s.OldSha) { throw "Wrong public $($s.Id) 0.9.5 installer digest" }
    $s | Add-Member -NotePropertyName OldPath -NotePropertyValue $old
    if (!(Test-Path -LiteralPath $s.New) -or (Get-FileHash $s.New -Algorithm SHA256).Hash -ne $s.NewSha) { throw "Candidate artifact missing or not byte-identical to the standard build: $($s.New)" }
}
if ((Test-Path -LiteralPath $clipProfile) -or (Has-ClipStartup) -or (Get-Process Buffer -ErrorAction SilentlyContinue)) {
    throw 'The profile is not pristine; refusing to touch existing Clip state'
}
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ClipUpgradeQa {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern void keybd_event(byte key,byte scan,uint flags,UIntPtr extra);
    public static void Key(int key,bool up) { keybd_event((byte)key,0,up ? 2U : 0U,UIntPtr.Zero); }
}
'@
function Wait-Until([scriptblock]$Body,[string]$Message,[int]$TimeoutMs=10000) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        if (& $Body) { return }
        Start-Sleep -Milliseconds 100
    } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
    throw $Message
}
function Send-Physical([IntPtr]$Owner,[int]$Key,[int[]]$Mods=@()) {
    if ([ClipUpgradeQa]::GetForegroundWindow() -ne $Owner) { throw 'Cannot deliver input to a non-fixture foreground HWND' }
    try {
        foreach ($m in $Mods) { [ClipUpgradeQa]::Key($m,$false); Start-Sleep -Milliseconds 40 }
        [ClipUpgradeQa]::Key($Key,$false)
        Start-Sleep -Milliseconds 45
    } finally {
        [ClipUpgradeQa]::Key($Key,$true)
        for ($i=$Mods.Length-1; $i -ge 0; $i--) { [ClipUpgradeQa]::Key($Mods[$i],$true) }
    }
    Start-Sleep -Milliseconds 220
}
function Show-Fixture {
    $backdrop.Activate()
    [void][ClipUpgradeQa]::SetForegroundWindow($backdrop.Handle)
    Wait-Until { [ClipUpgradeQa]::GetForegroundWindow() -eq $backdrop.Handle } 'Unable to focus local fixture'
}
function Installed-Process([string]$Exe) {
    foreach ($candidate in (Get-CimInstance Win32_Process -Filter "Name='Buffer.exe'")) {
        if ($candidate.ExecutablePath -eq $Exe) { Get-Process -Id $candidate.ProcessId -ErrorAction SilentlyContinue }
    }
}
function Start-Setup([string]$Name,[string[]]$Flags) {
    $p = Start-Process -FilePath $Name -ArgumentList $Flags -PassThru
    $null = $p.Handle
    return $p
}
function Complete-Setup($P,[string]$Description) {
    if (!$P.WaitForExit(120000)) { throw "$Description did not finish" }
    if ($P.ExitCode) { throw "$Description exited $($P.ExitCode)" }
}
function Assert-Arp($Spec,[string]$Ver,[string]$ExePath) {
    $key=Join-Path $arpRoot $Spec.Arp
    if (!(Test-Path $key) -or (Test-Path (Join-Path $arpRoot $Spec.OtherArp))) { throw "$($Spec.Id) wrong or duplicate ARP key" }
    $receipt=Get-ItemProperty $key
    if ($receipt.DisplayVersion -ne $Ver -or $receipt.UninstallString -notmatch [regex]::Escape($Spec.Uninstall)) {
        throw "$($Spec.Id) incorrect ARP receipt: $($receipt.DisplayVersion)"
    }
    if (!(Test-Path -LiteralPath $ExePath) -or !(Test-Path -LiteralPath $marker) -or (Get-Content $marker -Raw).Trim() -ne $ExePath) {
        throw "$($Spec.Id) installed executable/Hub marker do not agree"
    }
    return $receipt
}
function Clip-Hidden($App) {
    $App.Refresh()
    return !$App.HasExited -and ($App.MainWindowHandle -eq [IntPtr]::Zero -or ![ClipUpgradeQa]::IsWindowVisible($App.MainWindowHandle))
}
function Open-WithFallback($App) {
    Show-Fixture
    Send-Physical $backdrop.Handle 0x56 @(0x11,0x12) # Control+Alt+V, not overridden Win+V.
    Wait-Until {
        $App.Refresh()
        if ($App.HasExited) { throw 'Installed Clip exited' }
        $App.MainWindowHandle -ne [IntPtr]::Zero -and [ClipUpgradeQa]::IsWindowVisible($App.MainWindowHandle) -and [ClipUpgradeQa]::GetForegroundWindow() -eq $App.MainWindowHandle
    } 'Installed Clip did not open from the configured fallback hotkey'
    return $App.MainWindowHandle
}
$backdrop = [Windows.Forms.Form]::new()
$backdrop.StartPosition = 'Manual'
$backdrop.Bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$backdrop.FormBorderStyle = 'None'
$backdrop.ShowInTaskbar = $false
$backdrop.BackColor = [Drawing.Color]::FromArgb(26,185,210)
$backdrop.Show()
$shell = New-Object -ComObject WScript.Shell
$failures = [Collections.Generic.List[string]]::new()
try {
    foreach ($spec in $specs) {
        $report=[ordered]@{
            family=$spec.Id; status='failed'; oldSetupSha256=$spec.OldSha;
            candidateSetupSha256=(Get-FileHash $spec.New -Algorithm SHA256).Hash; arp=$spec.Arp;
            sourceRevision=(git rev-parse HEAD); osVersion=[Environment]::OSVersion.Version.ToString()
        }
        $oldApp=$null; $newApp=$null; $ownedProfile=$false
        $dir=Join-Path $env:LOCALAPPDATA $spec.folder
        $installed=Join-Path $dir 'Buffer.exe'
        $uninstaller=Join-Path $dir $spec.Uninstall
        try {
            if ((Test-Path -LiteralPath $dir) -or (Test-Path -LiteralPath (Join-Path $arpRoot $spec.Arp))) { throw 'Installation directory or ARP key already exists' }
            $ownedProfile=$true
            New-Item -ItemType Directory -Force $clipProfile | Out-Null
            New-Item -ItemType File -Path $keepWindowsWinV | Out-Null
            $prefHash=(Get-FileHash $keepWindowsWinV -Algorithm SHA256).Hash
            $labelA = if ($spec.Id -eq 'inno') { 'clipqainnopreservedhistoryalpha' } else { 'clipqanativepreservedhistoryalpha' }
            $labelB = if ($spec.Id -eq 'inno') { 'clipqainnonewerclipboardbeta' } else { 'clipqanativenewerclipboardbeta' }
            # Set generated contents before any Clip process may read the clipboard.
            [Windows.Forms.Clipboard]::SetText($labelA)
            $flags = @($spec.Flags)
            if ($spec.Id -eq 'inno') { $flags += ('/DIR="' + $dir + '"') }
            Complete-Setup (Start-Setup $spec.OldPath $flags) "$($spec.Id) public 0.9.5 install"
            $arpBefore=Assert-Arp $spec $versionOld $installed
            $report.oldArpVersion=$arpBefore.DisplayVersion
            $report.oldPeVersion=(Get-Item $installed).VersionInfo.FileVersion
            $oldApp=Installed-Process $installed
            if (!$oldApp) { $oldApp=Start-Process $installed -ArgumentList '--background' -PassThru }
            if (@($oldApp).Count -ne 1) { throw 'Multiple unexpected Clip background processes' }
            Wait-Until { Test-Path -LiteralPath $history } '0.9.5 did not save generated text'
            $oldHash=(Get-FileHash $history -Algorithm SHA256).Hash
            [Windows.Forms.Clipboard]::SetText($labelB)
            Wait-Until { (Get-FileHash $history -Algorithm SHA256).Hash -ne $oldHash } '0.9.5 did not persist the second generated record'
            $historyHash=(Get-FileHash $history -Algorithm SHA256).Hash
            $signature=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($history),0,8)
            if ($signature -ne 'BUFFER01') { throw 'Not the real encrypted history store' }
            $oldPid=$oldApp.Id
            if ($spec.Id -eq 'inno') {
                # Same flags as the in-app updater, with explicit graceful shutdown of the old PID.
                $flags += @('/BUFFERUPDATE=1','/MERGETASKS=!startup',"/BUFFERPID=$oldPid")
                $installer = Start-Setup (Resolve-Path -LiteralPath $spec.New).Path $flags
                Start-Sleep -Milliseconds 450
                Complete-Setup (Start-Setup $installed @('--exit')) 'Clip cooperative exit request'
                Wait-Until { $oldApp.HasExited } '0.9.5 did not exit gracefully for Inno'
            } else {
                $installer = Start-Setup (Resolve-Path -LiteralPath $spec.New).Path $flags
            }
            Complete-Setup $installer "$($spec.Id) 0.9.5 to 0.9.6 upgrade"
            Wait-Until { $oldApp.HasExited } 'Old Clip process never exited during upgrade'
            $arpAfter=Assert-Arp $spec $versionNew $installed
            if ($arpAfter.UninstallString -ne $arpBefore.UninstallString) { throw 'In-place ARP uninstall target changed' }
            $report.newArpVersion=$arpAfter.DisplayVersion; $report.sameArpTarget=$true
            $version=(Get-Item $installed).VersionInfo
            if ($version.FileVersion -ne $versionNew -or $version.ProductVersion -ne $versionNew) { throw 'Candidate PE version is not 0.9.6' }
            $report.newFileVersion=$version.FileVersion; $report.newProductVersion=$version.ProductVersion
            if (!(Test-Path -LiteralPath $keepWindowsWinV) -or (Get-FileHash $keepWindowsWinV -Algorithm SHA256).Hash -ne $prefHash) { throw 'Keep system Win+V preference was lost or changed' }
            if (Has-ClipStartup) { throw 'Upgrade silently opted in to startup' }
            $report.settingsFileUnchanged=$true; $report.startupRemainsOff=$true
            if (!(Test-Path -LiteralPath $history)) { throw 'Encrypted history was deleted' }
            $report.rawStoreDidNotChange=(Get-FileHash $history -Algorithm SHA256).Hash -eq $historyHash
            Wait-Until { $null -ne (Installed-Process $installed) } 'New release did not restart from its original install location'
            $newApp=Installed-Process $installed
            if (@($newApp).Count -ne 1 -or $newApp.Id -eq $oldPid) { throw 'Unexpected replacement process' }
            $report.restarted=$true
            Start-Sleep -Milliseconds 700
            $report.restartWasBackground=(Clip-Hidden $newApp)
            if (!$report.restartWasBackground) {
                if ($spec.Id -eq 'inno') { throw 'Inno updater did not restart with --background' }
                # Pinned native-setup relaunches the EXE without arguments; close its visible panel.
                $newApp.Refresh()
                $nativePanel=$newApp.MainWindowHandle
                if (!$shell.AppActivate($newApp.Id)) { throw 'Native Preview restarted but its panel could not be activated' }
                Wait-Until { [ClipUpgradeQa]::GetForegroundWindow() -eq $nativePanel } 'Restarted native Preview panel not in foreground'
                Send-Physical $nativePanel 0x1B
                Wait-Until { Clip-Hidden $newApp } 'Native Preview did not dismiss its restart panel'
            }
            Show-Fixture
            Send-Physical $backdrop.Handle 0x56 @(0x5B)
            Start-Sleep -Milliseconds 450
            if (!(Clip-Hidden $newApp)) { throw 'Preserved setting failed: Clip intercepted Win+V' }
            $report.keptSystemWinV=$true
            $hwnd=Open-WithFallback $newApp
            $report.fallbackOpened=$true
            # Prove logically that pre-upgrade history survived using only the actual GUI and synthetic records.
            if ([ClipUpgradeQa]::GetForegroundWindow() -ne $hwnd) { throw 'Clip lost foreground before search' }
            $shell.SendKeys($labelA)
            Start-Sleep -Milliseconds 520
            $seq=[ClipUpgradeQa]::GetClipboardSequenceNumber()
            Send-Physical $hwnd 0x0D
            Wait-Until { [ClipUpgradeQa]::GetClipboardSequenceNumber() -ne $seq } 'Old record could not be copied from 0.9.6'
            if ([Windows.Forms.Clipboard]::GetText() -cne $labelA) { throw '0.9.6 returned a different synthetic record' }
            $report.preservedOldRecordCopied=$true
            # Cooperative stop before uninstall keeps uninstall behavior separate from installer-driven restart.
            Complete-Setup (Start-Setup $installed @('--exit')) 'Stop Clip before uninstall'
            Wait-Until { $newApp.HasExited } 'New Clip did not stop'
            Complete-Setup (Start-Setup $uninstaller $spec.Flags) "$($spec.Id) 0.9.6 uninstall"
            if ((Test-Path $installed) -or (Test-Path (Join-Path $arpRoot $spec.Arp))) { throw 'Installer did not remove its program and own ARP key' }
            if (!(Test-Path -LiteralPath $history) -or !(Test-Path -LiteralPath $keepWindowsWinV)) { throw 'Uninstall removed generated user settings or history' }
            $report.userRecordsSurvivedUninstall=$true
            $report.hubMarkerRemovedByUninstall=!(Test-Path -LiteralPath $marker)
            $report.status='pass'
            Write-Host "$($spec.Id) published 0.9.5 -> candidate 0.9.6: ARP, PE, restart, original synthetic history and Win+V preference verified."
        } catch {
            $report.error=$_.Exception.Message
            $failures.Add("$($spec.Id): $($_.Exception.Message)")
            Write-Warning $report.error
        } finally {
            $report | ConvertTo-Json -Depth 5 | Set-Content -Encoding utf8NoBOM (Join-Path $root "$($spec.Id).json")
            foreach ($proc in @($oldApp,$newApp)) {
                if ($proc -and !$proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
            }
            if ($ownedProfile -and (Test-Path -LiteralPath $uninstaller)) {
                try { Complete-Setup (Start-Setup $uninstaller $spec.Flags) 'QA-owned cleanup uninstall' } catch { Write-Warning $_ }
            }
            if ($ownedProfile -and (Test-Path -LiteralPath $clipProfile)) {
                Move-Item -LiteralPath $clipProfile -Destination (Join-Path $download "$($spec.Id)-disposable-profile")
            }
        }
    }
} finally {
    [Windows.Forms.Clipboard]::Clear()
    $backdrop.Close(); $backdrop.Dispose()
}
if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
