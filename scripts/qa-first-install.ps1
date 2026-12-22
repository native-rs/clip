[CmdletBinding()]
param([string]$Previous,[string]$Version,[string]$Candidate)
$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') {throw 'Isolated CI runner required'}
if($env:GITHUB_REPOSITORY -cne 'native-rs/clip'){throw 'Wrong repository'}
$product=@{app='Clip'; id='native.clip'; exe='Buffer.exe'; userDir='Buffer'}
$known=@{
  '0.9.0'='0e17b4e4f32586889966184384ec19163ca3b64cee514cab87f7520c60605379'
  '0.9.1'='f96b6234e697a92261405829180adb84e673994d6ae36249868f7903af797eff'
  '0.9.2'='7ec9ec62e908254d8f769a0392f6a82d5b1a564b7b63c50349b5dd1bc1d40c8b'
  '0.9.3'='6fb718edbc11ceaf376edc59ffd29c2f49527568666414ed29f4c3f906627fe6'
  '0.9.4'='6671e41bc7a2a25f42d2528c834b55be59412810c3d9c68db1f7e0cbe33a4457'
  '0.9.5'='7b6c78158c5c044599c8d2354bc894caa5385ec43ce174ef910d0411e1f98db5'
}
$sum=$known[$Previous];if(!$sum){throw 'Unknown historical installer'}
$isNSIS=$Previous -in @('0.9.0','0.9.1')
if($Version -notmatch '^\d+\.\d+\.\d+$' -or [version]$Version -le [version]$Previous){throw 'Invalid candidate version'}
$app=$product.app;$exeName=$product.exe;$id=$product.id
$dir=Join-Path $env:LOCALAPPDATA "Programs/native/$app Preview"
$arpRoot='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$key=Join-Path $arpRoot "native.$app.Preview_is1"
$markerDir=Join-Path $env:LOCALAPPDATA 'native/components'
$marker=Join-Path $markerDir "$id.path";$off=Join-Path $markerDir "$id.off"
$profile=Join-Path $env:LOCALAPPDATA $product.userDir
$link=Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\native.\$app Preview.lnk"
$send=Join-Path $env:APPDATA "Microsoft\Windows\SendTo\$app Preview.lnk"
$wsh=New-Object -ComObject WScript.Shell
function InvokeSetup([string]$file,[string]$arg) {
 $p=Start-Process -FilePath $file -ArgumentList $arg -PassThru
 try {$null=$p.Handle;if(!$p.WaitForExit(90000)){throw "Timeout: $file"};return $p.ExitCode}finally{$p.Dispose()}
}
function Sha($f){(Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()}
function Snap {
 $state=[ordered]@{}
 foreach($f in Get-ChildItem -LiteralPath $dir -File -Force -Recurse|Sort-Object FullName){$state['file:'+$f.FullName.Substring($dir.Length)]=Sha $f.FullName}
 $ak=Get-Item -LiteralPath $key
 foreach($k in $ak.GetValueNames()|Sort-Object){$state['arp:'+$k]=@($ak.GetValueKind($k).ToString(),$ak.GetValue($k))}
 foreach($f in @($marker,$off,$sentinel,$link,$send)){if(Test-Path -LiteralPath $f -PathType Leaf){$state['artifact:'+$f]=Sha $f}}
 return $state|ConvertTo-Json -Compress -Depth 6
}
function RequireShellEntries {
 if(!(Test-Path -LiteralPath $link) -or $wsh.CreateShortcut($link).TargetPath -ine "$dir\$exeName"){throw 'Missing/misdirected original Start link'}
 if($id -eq 'native.flow'){
   $f=$wsh.CreateShortcut($send)
   $menu=Get-Item -LiteralPath 'HKCU:\Software\Classes\Directory\Background\shell\native.Flow.Preview\command'
   if($f.TargetPath -ine "$dir\$exeName" -or $f.Arguments -cne '--send-to' -or $menu.GetValue('') -ine ('"'+$dir+'\Flow.exe" --paste-here "%V\."')){throw 'Flow routing no longer matches the original path'}
 }
}
if((Test-Path -LiteralPath $dir) -or (Test-Path -LiteralPath $key) -or (Test-Path -LiteralPath $markerDir)){throw 'Not a clean tester'}
$c=(Resolve-Path -LiteralPath $Candidate).Path
$name="$app-Preview-Setup-$Previous-x64.exe"
$f=Join-Path $env:RUNNER_TEMP $name
Invoke-WebRequest "https://github.com/$env:GITHUB_REPOSITORY/releases/download/v$Previous/$name" -OutFile $f -TimeoutSec 90
if((Sha $f) -cne $sum){throw 'Wrong public historical installer bytes'}
$oldArgs=if($isNSIS){'/S'}else{'/silent'}
if((InvokeSetup $f $oldArgs) -ne 0){throw 'Original published installer failed'}
if((Get-ItemProperty $key).DisplayVersion -cne $Previous -or [IO.File]::ReadAllText($marker) -ine "$dir\$exeName"){throw 'Unexpected old install identity'}
RequireShellEntries
$null=New-Item $profile -ItemType Directory -Force
$sentinel=Join-Path $profile 'user-state-preserve.fixture'
[IO.File]::WriteAllText($sentinel,'synthetic user content')
[IO.File]::WriteAllText($off,'')
$foreign=Join-Path $dir 'user-note-preserve.fixture';[IO.File]::WriteAllText($foreign,'user-owned')
$oldExe=Sha (Join-Path $dir $exeName)
$un=Join-Path $dir 'Uninstall.exe';$original=[IO.File]::ReadAllBytes($un)
if($isNSIS){
# Foreign modified predecessor must remain intact; never adopt by path or name alone.
[IO.File]::WriteAllBytes($un,([byte[]]($original+0x00)))
$before=Snap
if((InvokeSetup $c '/silent') -eq 0 -or $before -cne (Snap)){throw 'Changed historical uninstaller was accepted or rejection mutated original user state'}
[IO.File]::WriteAllBytes($un,$original)
}
# Genuine predecessor with a locked owned file: decline/roll back without changing its state.
$before=Snap
$lock=[IO.File]::Open($un,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
try {$code=InvokeSetup $c '/silent'}finally{$lock.Dispose()}
if($code -eq 0 -or $before -cne (Snap)){throw 'Rollback on locked legacy uninstaller changed the original installation'}
# Same candidate, same public old install; no uninstall/reinstall dance.
$exit=InvokeSetup $c '/silent'; if($exit -ne 0){throw "Direct historical upgrade $Previous -> $Version failed ($exit)"}
if((Get-ItemProperty $key).DisplayVersion -cne $Version -or (Get-Item "$dir\$exeName").VersionInfo.ProductVersion -cne $Version -or [IO.File]::ReadAllText($marker) -ine "$dir\$exeName" -or $oldExe -ceq (Sha "$dir\$exeName")){throw 'Candidate did not replace the exact old installation'}
$ownArp=@(Get-ChildItem -LiteralPath $arpRoot | ForEach-Object { if(([string]$_.GetValue('InstallLocation')).TrimEnd('\') -ieq $dir.TrimEnd('\')) {$_.PSChildName} })
if($ownArp.Count -ne 1 -or $ownArp[0] -ine "native.$app.Preview_is1"){throw 'Duplicate or wrong installed app record'}
if(!(Test-Path $off) -or [IO.File]::ReadAllText($sentinel) -cne 'synthetic user content' -or [IO.File]::ReadAllText($foreign) -cne 'user-owned'){throw 'User settings, opt-out or foreign file changed'}
RequireShellEntries
$updated=Sha "$dir\$exeName"
if((InvokeSetup $un '/silent') -ne 0 -or (Test-Path $key) -or (Test-Path "$dir\$exeName") -or (Test-Path $marker) -or !(Test-Path $off) -or !(Test-Path $sentinel) -or !(Test-Path $foreign)){throw 'Remove after upgrade damaged data or left installed state'}
[ordered]@{app=$id;old=$Previous;candidate=$Version;oldSetup=$sum;newSetup=(Sha $c);oldExe=$oldExe;newExe=$updated;modifiedNsisRejected=$isNSIS;lockedRollback=$true;retainedUserState=$true;arpCountBeforeRemove=1;standalone=$true} | ConvertTo-Json | Tee-Object 'nsis-upgrade.json'
