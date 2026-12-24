# Same preflight for early diagnostic and every independent installed lane.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet(100,150)][int]$Scale)
$ErrorActionPreference='Stop'
$proof='target/win11-arm/desktop-capability.json'
if((Test-Path $proof) -or (Test-Path 'target/win11-arm/settings-readiness-failure.json')){
    throw 'Stale desktop proof on supposedly fresh hosted runner'
}
./scripts/qa-win11-desktop.ps1
./scripts/qa-runner-display-scale.ps1 -Percent $Scale -AllowKnownSettingsHost
if(Test-Path $proof){
    $observed=Get-Content -LiteralPath $proof -Raw | ConvertFrom-Json
    if($observed.status -cne 'not-tested-settings-unavailable' -or $observed.scale -ne $Scale){
        throw 'Unexpected early host classification'
    }
}else{
    ./scripts/qa-win11-input-capability.ps1 -Scale $Scale
}
if(!(Test-Path $proof)){throw 'Missing desktop classification'}
