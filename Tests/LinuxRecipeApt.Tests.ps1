BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
}
Describe 'Linux recipes and the dpkg lock' {
    # A freshly started Ubuntu runs unattended-upgrades, which holds the dpkg lock for minutes.
    # Seen in the lab: the gateway's "apt-get install docker.io" failed at once with
    # "Could not get lock /var/lib/dpkg/lock-frontend ... held by process (unattended-upgr)".
    It 'waits for the dpkg lock in every apt-get call whose failure stops the step' {
        $recipes = Join-Path $PASModuleRoot 'Recipes'
        $calls = @(Get-ChildItem -Path $recipes -Recurse -Filter '*.sh' | ForEach-Object {
                $file = $_
                $number = 0
                foreach ($line in [IO.File]::ReadAllLines($file.FullName)) {
                    $number++
                    if ($line -match 'apt-get\s' -and $line -notmatch '^\s*#' -and $line -notmatch 'command -v apt-get\s*>/dev/null;?\s*then\s*$' -and $line -notmatch '\|\|\s*true\s*$') {
                        [pscustomobject]@{ Where = ('{0}:{1}' -f $file.Name, $number); Line = $line.Trim() }
                    }
                }
            })
        $calls.Count | Should -BeGreaterThan 2
        $missing = @($calls | Where-Object { $_.Line -notmatch 'DPkg::Lock::Timeout=\d+' } | ForEach-Object { $_.Where + ' ' + $_.Line })
        $missing | Should -BeNullOrEmpty
    }
}
