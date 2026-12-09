# Vault key logic; expanded only into the shipped key installer and verifier.
# The operator's own keys were uploaded to a staging folder (PackagesRoot\OperatorKeys). They are admitted into
# KeysDir only when every file matches the SHA-256 the controller computed (Settings.OperatorKeyHashes), and a
# protected receipt records what was admitted. The toolkit never generates keys.
function Assert-PASeasyKeyInstallerIdentity {
    if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne 'S-1-5-18') { throw 'Installing the Vault keys requires the durable SYSTEM worker' }
}
function Get-PASeasyKeyNames { @('server.key', 'recprv.key', 'recpub.key', 'rndbase.dat') }
function Assert-PASeasyKeyDirectory {
    param([string]$Path)
    $null = Get-PASeasyVaultCanonicalPath $Path
    Assert-PASeasyVaultAncestors $Path
    $null = Assert-PASeasyVaultEntry $Path -Directory -Protected
    Assert-PASeasyVaultTree $Path -Protected -AllowInheritedDescendants
}
function Read-PASeasyKeyJson {
    param([string]$Path)
    $item = Assert-PASeasyVaultEntry $Path -Protected
    if ($item.PSIsContainer -or $item.Length -lt 2 -or $item.Length -gt 16384) { throw 'Vault key receipt length is invalid' }
    try {
        [IO.File]::ReadAllText($Path) |
            ConvertFrom-Json -ErrorAction Stop
    } catch { throw 'Vault key receipt is invalid; explicit reconciliation required' }
}
function Test-PASeasyKeyReceipt {
    # Schema 2 with source Operator. Keys admitted by an older version (schema 1, or source Generate) are still
    # verified, so a Vault installed before keeps passing its checks; new keys are never made.
    param([hashtable]$Settings)
    Assert-PASeasyKeyDirectory $Settings.KeysDir
    $receipt = Read-PASeasyKeyJson (Join-Path $Settings.KeysDir '.paeasy-key-generation.json')
    $claim = Read-PASeasyKeyJson (Join-Path $Settings.KeysDir '.paeasy-key-generation.claim.json')
    if ($receipt.schemaVersion -notin @(1, 2) -or
        $claim.schemaVersion -ne $receipt.schemaVersion -or
        $receipt.generationId -cnotmatch '^[a-f0-9]{32}$' -or
        $claim.generationId -cne $receipt.generationId) { throw 'Vault key receipt identity is invalid' }
    if ($receipt.schemaVersion -eq 2) {
        if ([string]$receipt.source -cnotin @('Generate', 'Operator') -or $claim.source -cne $receipt.source) { throw 'Vault key receipt identity is invalid' }
    }
    $records = @($receipt.files)
    if ($records.Count -ne 4) { throw 'Vault key receipt must describe exactly four files' }
    foreach ($name in @(Get-PASeasyKeyNames)) {
        $record = @($records | Where-Object { $_.name -ceq $name })
        if ($record.Count -ne 1 -or
            $record[0].length -isnot [long] -and
            $record[0].length -isnot [int] -or
            $record[0].length -le 0 -or
            $record[0].length -gt 1048576 -or
            $record[0].sha256 -cnotmatch '^[A-F0-9]{64}$') { throw 'Vault key receipt file descriptor is invalid' }
        $path = Join-Path $Settings.KeysDir $name
        $item = Assert-PASeasyVaultEntry $path -Protected
        if ($item.PSIsContainer -or
            $item.Length -ne $record[0].length -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $record[0].sha256) { throw 'Vault keys differ from their trusted receipt' }
    }
    $true
}
function Get-PASeasyKeyBytesHash {
    param([byte[]]$Bytes)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '') } finally { $sha.Dispose() }
}
function Install-PASeasyVaultKeys {
    # Staging folder, never KeysDir, receives the upload, so an upload can never replace keys that are already
    # there. Each staged file must have the SHA-256 the controller recorded for the chosen file. Only then the
    # intent (claim) is written and the four files are created in KeysDir (create-only, private SYSTEM/Administrators
    # ACL), followed by the receipt. A trusted receipt makes the step a no-op; a claim without a receipt stops.
    param([hashtable]$Settings)
    Assert-PASeasyKeyInstallerIdentity
    Assert-PASeasyKeyDirectory $Settings.KeysDir
    $receiptPath = Join-Path $Settings.KeysDir '.paeasy-key-generation.json'
    $claimPath = Join-Path $Settings.KeysDir '.paeasy-key-generation.claim.json'
    if (Test-Path -LiteralPath $receiptPath) {
        $null = Test-PASeasyKeyReceipt $Settings
        return [pscustomobject]@{
            Changed = $false
            Message = 'Protected keys match their trusted completion receipt'
        }
    }
    if (Test-Path -LiteralPath $claimPath) { throw 'An earlier key installation was interrupted (intent without receipt); it needs explicit reconciliation, nothing was changed' }
    $expected = $Settings.OperatorKeyHashes
    if ($expected -isnot [Collections.IDictionary]) { throw 'No key hashes were recorded for the Vault keys: choose the folder with your Vault keys' }
    $staging = Join-Path $Settings.PackagesRoot 'OperatorKeys'
    $hashNames = @{ 'server.key' = 'ServerKey'; 'recprv.key' = 'RecPrvKey'; 'recpub.key' = 'RecPubKey'; 'rndbase.dat' = 'RndBase' }
    foreach ($name in @(Get-PASeasyKeyNames)) {
        if (Test-Path -LiteralPath (Join-Path $Settings.KeysDir $name)) { throw "Unmarked key material exists ($name in the Keys folder); your keys were not installed over it, nothing was changed" }
    }
    $records = @()
    foreach ($name in @(Get-PASeasyKeyNames)) {
        $want = [string]$expected[$hashNames[$name]]
        if ($want -cnotmatch '^[A-F0-9]{64}$') { throw "Vault key $name has no recorded SHA-256" }
        $path = Join-Path $staging $name
        if (-not (Test-Path -LiteralPath $path)) { throw "Vault key $name was not uploaded" }
        $item = Assert-PASeasyVaultEntry $path -Protected -AllowInherited
        if ($item.PSIsContainer -or $item.Length -le 0 -or $item.Length -gt 1048576) { throw "Vault key $name is empty or too large" }
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $want) { throw "Vault key $name differs from the file that was chosen on the controller" }
        $records += @{
            name = $name
            length = [long]$item.Length
            sha256 = $want
        }
    }
    $claim = @{schemaVersion = 2; generationId = [guid]::NewGuid().ToString('N'); source = 'Operator' }
    Write-PASeasyVaultOwnedFile $claimPath ([Text.Encoding]::UTF8.GetBytes(($claim | ConvertTo-Json -Compress))) -CreateNew
    foreach ($record in $records) {
        $bytes = $null
        try {
            $bytes = [IO.File]::ReadAllBytes((Join-Path $staging $record.name))
            if ((Get-PASeasyKeyBytesHash $bytes) -cne $record.sha256) { throw "Vault key $($record.name) changed while it was installed; partial state retained" }
            Write-PASeasyVaultOwnedFile (Join-Path $Settings.KeysDir $record.name) $bytes -CreateNew
        } finally { if ($bytes) { [Array]::Clear($bytes, 0, $bytes.Length) } }
    }
    $receipt = @{}
    foreach ($key in $claim.Keys) { $receipt[$key] = $claim[$key] }
    $receipt.files = $records
    Write-PASeasyVaultOwnedFile $receiptPath ([Text.Encoding]::UTF8.GetBytes(($receipt | ConvertTo-Json -Compress -Depth 5))) -CreateNew
    $null = Test-PASeasyKeyReceipt $Settings
    [pscustomobject]@{Changed = $true; Message = 'Four Vault keys admitted (SHA-256 matches the chosen files) with a protected receipt' }
}
