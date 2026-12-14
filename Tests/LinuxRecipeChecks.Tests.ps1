# Rules for the shell recipes of PTA and the HTML5 Gateway. These tests read the script text: the suite has
# no Linux server to run the recipes on. Each rule names the failure it prevents.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:recipes = Join-Path $PASModuleRoot 'Recipes'
    $script:gateway = [IO.File]::ReadAllText((Join-Path $script:recipes 'Html5Gateway/Task.sh'))
    $script:ptaTask = [IO.File]::ReadAllText((Join-Path $script:recipes 'Pta/Task.sh'))
    $script:ptaVerify = [IO.File]::ReadAllText((Join-Path $script:recipes 'Pta/Verify.sh'))
}

Describe 'Package installs in every Linux recipe' {
    # LinuxAptSafety.Tests.ps1 has the reason (PSMP: a libc6 upgrade made needrestart end the running step).
    It 'never runs apt-get install without --no-upgrade and NEEDRESTART_SUSPEND' {
        $lines = @(Get-ChildItem -Path $script:recipes -Recurse -Filter '*.sh' | ForEach-Object {
                foreach ($line in [IO.File]::ReadAllLines($_.FullName)) {
                    if ($line -match 'apt-get\s.*\binstall\b' -and $line -notmatch '^\s*#') {
                        $_.Name + ': ' + $line.Trim()
                    }
                }
            })
        $lines.Count | Should -BeGreaterThan 3
        @($lines | Where-Object { $_ -notmatch '--no-upgrade' -or $_ -notmatch 'NEEDRESTART_SUSPEND=1' }) | Should -BeNullOrEmpty
    }
    It 'exempts the gateway step from needrestart before each apt-get of the gateway recipe' {
        $script:gateway | Should -Match ([regex]::Escape('$nrconf{override_rc}{qr(^paeasy-.*)} = 0;'))
        foreach ($stage in @('  Extract)', '  Prerequisites)')) {
            $start = $script:gateway.IndexOf($stage)
            $guard = $script:gateway.IndexOf('paeasy_needrestart_guard', $start)
            $apt = $script:gateway.IndexOf('apt-get', $start)
            $start | Should -BeGreaterThan 0
            $guard | Should -BeGreaterThan $start
            $guard | Should -BeLessThan $apt
        }
    }
}

Describe 'HTML5 Gateway image check' {
    It 'refuses the image when its SHA-512 file is missing or holds no hash' {
        # The old form searched for the text of the file: an empty text matches every image.
        $script:gateway | Should -Not -Match 'grep -qiF "\$\(grep'
        $script:gateway | Should -Match ([regex]::Escape('[[ -n $expected ]] ||'))
        $script:gateway | Should -Match ([regex]::Escape('[[ ${actual,,} = "${expected,,}" ]] ||'))
    }
}

Describe 'PTA recipe' {
    It 'keeps asking for the PTA version while the web application refuses the connection' {
        $line = @($script:ptaVerify -split "`n" | Where-Object { $_ -match 'version=\$\(curl' })
        $line.Count | Should -Be 1
        $line[0].TrimEnd() | Should -Match '\|\| true$'
    }
    It 'never hands a password to another program as an argument' {
        $lines = @($script:ptaTask -split "`n" | Where-Object {
                $_ -match '\b(sed|grep|awk|echo|printf)\b[^|]*\$(root_password|vault_password)' })
        $lines | Should -BeNullOrEmpty
        $script:ptaTask | Should -Match ([regex]::Escape('line=${line//"$root_password"/<password>}'))
        $script:ptaTask | Should -Match ([regex]::Escape('line=${line//"$vault_password"/<password>}'))
    }
}
