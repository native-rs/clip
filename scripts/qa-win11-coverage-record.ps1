# Collect actual local receipt + raw proof files from this successful lane only.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet(100,150)][int]$Scale,
      [Parameter(Mandatory)][ValidateRange(1,3)][int]$Replica,
      [Parameter(Mandatory)][ValidateSet('true','false')][string]$Eligible,
      [Parameter(Mandatory)][ValidateSet('true','false')][string]$Interactive)
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'native-rs/clip' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows'){
    throw 'Only on a disposable hosted desktop'
}
$desktop=Get-Content 'target/win11-arm/desktop-capability.json' -Raw | ConvertFrom-Json
if($desktop.scale -ne $Scale){throw 'Desktop proof scale differs from lane'}
$package=$null;$binding=$null;$geometry=$null
if($Eligible -ceq 'false'){
    if($Interactive -cne 'false' -or $desktop.status -cne 'not-tested-settings-unavailable' -or
       (Test-Path 'target/win11-arm/package-coverage.json') -or (Test-Path 'binding-evidence/native-preview-clean.json')){
        throw 'Unexpected evidence on noneligible pre-product host'
    }
}else{
    $package=Get-Content 'target/win11-arm/package-coverage.json' -Raw | ConvertFrom-Json
    if($Interactive -ceq 'true'){
        if($desktop.status -cne 'available'){throw 'Unexpected available desktop proof'}
        $binding=Get-Content 'binding-evidence/native-preview-clean.json' -Raw | ConvertFrom-Json
        $geometry=[ordered]@{}
        foreach($theme in 'light','dark'){
            $observed=Get-Content "target/win11-arm/$theme-geometry.json" -Raw | ConvertFrom-Json
            $geometry[$theme]=[ordered]@{before=@{dpi=$observed.before.dpi};after=@{dpi=$observed.after.dpi};reopened=@{dpi=$observed.reopened.dpi}}
        }
    }elseif($desktop.status -cne 'not-tested-host-overlay' -or (Test-Path 'binding-evidence/native-preview-clean.json')){
        throw 'Unexpected unavailable interactive desktop proof'
    }
}
[ordered]@{
    schema='native.clip.win11-coverage.v1'; source=$env:GITHUB_SHA;run_id=$env:GITHUB_RUN_ID;attempt=$env:GITHUB_RUN_ATTEMPT;
    scale=$Scale;replica=$Replica;desktop=$desktop;package=$package;binding=$binding;geometry=$geometry
} | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath 'target/win11-arm/coverage.json' -Encoding utf8NoBOM
