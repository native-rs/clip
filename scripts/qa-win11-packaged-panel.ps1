# The existing real packaged panel checks, with an explicit same-run receipt
# written only after the actual installer, measured DPI and removal succeeded.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet(100,150)][int]$Scale,
      [Parameter(Mandatory)][ValidateSet('true','false')][string]$Interactive)
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows'){
    throw 'Only on a disposable hosted desktop'
}
$wanted=[int]($Scale*96/100)
$hostProof=Get-Content 'target/win11-arm/desktop-capability.json' -Raw | ConvertFrom-Json
$expectedStatus=if($Interactive -ceq 'true'){'available'}else{'not-tested-host-overlay'}
if($hostProof.status -cne $expectedStatus -or $hostProof.scale -ne $Scale -or $hostProof.dpi -ne $wanted){throw 'Wrong eligible desktop classification'}
$build=Get-Content 'checks/binding-build.json' -Raw | ConvertFrom-Json
$family=$build.payloads.'native-preview'
if($build.schema -cne 'native.binding.qa.v1' -or $build.source -cne $env:GITHUB_SHA -or $build.app_id -cne 'native.clip' -or
   $build.version -notmatch '^\d+\.\d+\.\d+$' -or $family.exe -cne 'Buffer.exe' -or
   $family.setup_sha256 -cnotmatch '^[0-9a-f]{64}$' -or $family.exe_sha256 -cnotmatch '^[0-9a-f]{64}$'){throw 'Wrong exact build provenance'}
$installer=(Resolve-Path "dist/packages/Clip-Preview-Setup-$($build.version)-x64.exe").Path
$setupSha=(Get-FileHash $installer -Algorithm SHA256).Hash.ToLowerInvariant()
$setupBytes=(Get-Item -LiteralPath $installer).Length
if($setupSha -cne $family.setup_sha256){throw 'Wrong packaged installer'}
$os=Get-CimInstance Win32_OperatingSystem
$arch=[Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
if($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 22000 -or $arch -cne 'Arm64'){throw 'This is not Windows 11 ARM64 client'}
$dir=Join-Path $env:LOCALAPPDATA 'Programs/native/Clip Preview'
if(Test-Path $dir){throw 'Not a clean runner'}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class ClipPackageDpi {
 [DllImport("user32.dll")] public static extern System.IntPtr SetThreadDpiAwarenessContext(System.IntPtr v);
 [DllImport("user32.dll")] public static extern uint GetDpiForWindow(System.IntPtr h);
}
'@
function Measure-ActualDpi {
    $old=[ClipPackageDpi]::SetThreadDpiAwarenessContext([IntPtr](-4));$f=$null
    try {
        $f=[Windows.Forms.Form]::new()
        $dpi=[int][ClipPackageDpi]::GetDpiForWindow($f.Handle)
        if($dpi -ne $wanted){throw "Actual desktop is $dpi DPI, not $wanted"}
        return $dpi
    }finally{
        if($f){$f.Dispose()}
        if($old -ne [IntPtr]::Zero){[void][ClipPackageDpi]::SetThreadDpiAwarenessContext($old)}
    }
}
$dpiBefore=Measure-ActualDpi
$p=Start-Process $installer -ArgumentList '/silent' -PassThru -Wait
if($p.ExitCode){throw "Installer exit: $($p.ExitCode)"}
$exe=Join-Path $dir 'Buffer.exe'
try {
    $exeSha=(Get-FileHash $exe -Algorithm SHA256).Hash.ToLowerInvariant()
    $exeBytes=(Get-Item -LiteralPath $exe).Length
    if($exeSha -cne $family.exe_sha256){throw 'Wrong installed x64 executable'}
    $dpiAfter=Measure-ActualDpi
    if ($Interactive -ceq 'false') {
        Write-Warning 'Verified packaged install and executable hash only; interactive Windows 11 checks NOT TESTED (pre-install system overlay)'
    }else{
        foreach($theme in 'light','dark'){
            ./visual-tests/verify-window.ps1 -Executable $exe -Theme $theme -RequireClientFit -InstalledResident -OutputDirectory 'target/win11-arm'
            $observed=Get-Content "target/win11-arm/$theme-geometry.json" -Raw | ConvertFrom-Json
            foreach($frame in $observed.before,$observed.after,$observed.reopened){
                if($frame.dpi -ne $wanted){throw "Actual installed panel DPI is $($frame.dpi), not requested scale"}
            }
        }
        @{os=$os.Caption;build=$os.BuildNumber;hostArch=$arch;applicationArch='x64';installedSHA256=$exeSha} |
            ConvertTo-Json | Set-Content 'target/win11-arm/host.json'
    }
    # Re-measure after all eligible tests while exact installed PE still exists.
    if((Measure-ActualDpi) -ne $dpiAfter){throw 'Display scale changed during installed test'}
} finally {
    $p=Start-Process "$dir/Uninstall.exe" -ArgumentList '/silent' -PassThru -Wait
    if($p.ExitCode){throw 'Clean-up failed'}
}
$deadline=(Get-Date).AddSeconds(12)
while(((Test-Path $exe) -or (Test-Path "$dir/Uninstall.exe")) -and (Get-Date) -lt $deadline){Start-Sleep -Milliseconds 200}
if((Test-Path $exe) -or (Test-Path "$dir/Uninstall.exe")){throw 'Removal left program files behind'}
if(Test-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\native.Clip.Preview_is1'){throw 'Removal left the registered native package behind'}
$receipt=[ordered]@{
    version=$build.version;setup_name=(Split-Path -Leaf $installer);setup_sha256=$setupSha;setup_bytes=$setupBytes;
    exe_name=(Split-Path -Leaf $exe);exe_sha256=$exeSha;exe_bytes=$exeBytes;removed=$true;hostArch=$arch;
    osBuild=[int]$os.BuildNumber;osProductType=[int]$os.ProductType;dpi_before=$dpiBefore;dpi_after=$dpiAfter
}
$receipt | ConvertTo-Json | Set-Content -LiteralPath 'target/win11-arm/package-coverage.json' -Encoding utf8NoBOM
