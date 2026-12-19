[CmdletBinding()]
param([string]$NewSetup,[string]$ExpectedSha)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_WORKFLOW -cne 'Clip') { throw 'Requires isolated disposable GitHub runner' }
$dir=Join-Path $env:LOCALAPPDATA 'Programs\native\Clip Preview'
$key='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\native.Clip.Preview_is1'
$marker=Join-Path $env:LOCALAPPDATA 'native\components\native.clip.path'
$old=Join-Path $env:RUNNER_TEMP 'Clip-Preview-Setup-0.9.5-x64.exe'
New-Item evidence -Type Directory -Force | Out-Null
if ((Test-Path $dir) -or (Test-Path $key) -or (Test-Path $marker) -or (Get-Process Buffer -ErrorAction SilentlyContinue)) {throw 'Not a clean profile'}
function Run-Setup([string]$Path) {
  $p=Start-Process $Path -ArgumentList '/silent' -PassThru
  try { $null=$p.Handle; if (!$p.WaitForExit(120000)) { [void]$p.Kill(); throw "Setup timeout: $Path" }; return $p.ExitCode } finally { $p.Dispose() }
}
function Hash([string]$Path) { if (Test-Path -LiteralPath $Path -PathType Leaf) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash } else { 'MISSING' } }
function Snapshot {
  $arp=Get-ItemProperty $key
  [ordered]@{
    arpVersion = $arp.DisplayVersion;
    exeVersion = (Get-Item "$dir\Buffer.exe").VersionInfo.ProductVersion;
    exe = Hash "$dir\Buffer.exe"; uninstaller = Hash "$dir\Uninstall.exe";
    manifest = Hash "$dir\native.json"; marker = Hash $marker; userFile = Hash "$dir\my-file.txt";
    arpInstallLocation = $arp.InstallLocation
    tree = (@(Get-ChildItem -LiteralPath $dir -File -Recurse -Force | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($dir.Length) + '=' + (Hash $_.FullName) }) -join '\n')
    receipt = (@($arp.PSObject.Properties | Where-Object { $_.Name -notin 'PSPath','PSParentPath','PSChildName','PSDrive','PSProvider' } | Sort-Object Name | ForEach-Object { $_.Name + '=' + ($_.Value | ConvertTo-Json -Compress) }) -join '\n')
  }
}
Invoke-WebRequest 'https://github.com/native-rs/clip/releases/download/v0.9.5/Clip-Preview-Setup-0.9.5-x64.exe' -OutFile $old
if ((Hash $old) -ne '7b6c78158c5c044599c8d2354bc894caa5385ec43ce174ef910d0411e1f98db5' -or (Hash $NewSetup) -ne $ExpectedSha) { throw 'Incorrect release or QA package' }
if ((Run-Setup $old) -ne 0) { throw 'Old installation failed' }
[IO.File]::WriteAllText("$dir\my-file.txt",'user-owned fixture')
$before=Snapshot
if ($before.arpVersion -ne '0.9.5' -or ($before.exe,$before.uninstaller,$before.marker) -contains 'MISSING') { throw 'Historical installation preconditions not met' }
$lock=[IO.File]::Open("$dir\Uninstall.exe",[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
try { $exitCode=Run-Setup (Resolve-Path $NewSetup).Path } finally { $lock.Dispose() }
$after=Snapshot
$changed=@($before.Keys | Where-Object { $before[$_] -cne $after[$_] })
$accepted=$exitCode -ne 0 -and $changed.Count -eq 0
$proof=[ordered]@{ ref=$env:GITHUB_SHA; newSetup=(Hash $NewSetup); oldSetup=(Hash $old); newSetupExit=$exitCode; before=$before; after=$after; changed=$changed; failureWasAtomic=$accepted }
$proof | ConvertTo-Json -Depth 6 | Tee-Object evidence/lock.json
if (!$accepted) { throw "Locked uninstaller: return code $exitCode; changed fields: $($changed -join ', ')" }

# Do not leave a failed transaction that prevents the user from trying again.
$target = (Get-Content checks/version.txt -Raw).Trim()
$retry = Run-Setup (Resolve-Path $NewSetup).Path
$new = Snapshot
if ($retry -ne 0 -or $new.arpVersion -ne $target -or $new.exeVersion -ne $target -or $new.userFile -ne $before.userFile -or $new.marker -ne $before.marker) { throw 'Same installer could not complete a clean retry after unlocking' }
[ordered]@{ ref=$env:GITHUB_SHA; newSetup=(Hash $NewSetup); retryExit=$retry; version=$new.arpVersion; retainedUserFile=$true } | ConvertTo-Json | Set-Content evidence/retry.json
