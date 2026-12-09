param([Parameter(Mandatory = $true)][hashtable]$Settings)
$ErrorActionPreference = 'Stop'
# PAEASY_INCLUDE_VAULT_KEYS
try {
    $null = Test-PASeasyKeyReceipt $Settings
    [pscustomobject]@{
        Passed = $true
        # The same receipt covers generated keys and the operator's own keys.
        Message = 'The Vault keys match their protected completion receipt'
        Evidence = @('four nonempty files: trusted stable ACLs, exact lengths and SHA256 receipt match; contents never logged')
    }
} catch {
    [pscustomobject]@{
        Passed = $false
        Message = 'The Vault key material is not independently verified; preserve partial state for reconciliation'
        Evidence = @()
    }
}
