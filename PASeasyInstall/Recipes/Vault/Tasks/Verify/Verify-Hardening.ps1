# Verify vendor-reported completion; functional health is checked separately.
param([Parameter(Mandatory = $true)][hashtable]$Settings)
$ErrorActionPreference = 'Stop'
if ($Settings.Hardening.Contains('Skip') -and [bool]$Settings.Hardening.Skip) {
    return [pscustomobject]@{ Passed = $true; Message = 'Vendor hardening not requested'; Evidence = @() }
}
$log = Join-Path $Settings.AutomationRoot 'hardening.log'
$passed = $false
if (Test-Path -LiteralPath $log -PathType Leaf) {
    $text = [IO.File]::ReadAllText($log)
    $passed = $text.Contains('Hardening process was completed successfully!') -and $text -notmatch 'hardening failed'
}
[pscustomobject]@{ Passed = $passed; Message = "Vendor hardening completion: $passed; log: $log"; Evidence = @($log) }
