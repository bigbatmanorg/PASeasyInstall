function Get-PASMediaInventory {
    <#
    .SYNOPSIS
    Finds CyberArk installer media in files, folders and ZIP bundles. Read-only.
    .DESCRIPTION
    Recognises the installers by file name. Folders are searched four levels deep. A ZIP bundle (the
    CyberArk distribution ZIP that contains the installer ZIPs) is looked into through its directory
    only; nothing is extracted.

    Returns one object per installer with Component, Name, Version, Variant, Path, Entry, Source,
    Container and Damaged. Damaged is true for a package that is not a complete ZIP file (cut off or
    damaged); Get-PASMediaSelection does not choose it when another copy is there.

    A place that is a problem is returned as Component PathIssue with Level (Error or Warning), Name (the
    reason) and Message. Errors: TooLong (a path longer than Windows reads without long paths: 259
    characters for a file, 247 for a folder; nothing in it is found) and Unreadable (a folder that could not
    be listed). Warnings: LongFolder (a media path longer than 80 characters: the installers of a bundle,
    once extracted, need about 170 more) and OneDrive (online-only files, extraction problems). Component is Vault, PACLI, DR, KeyGen, PVWA, CPM, PSM, PSMP, HTML5GW, PTA, License,
    Prerequisite, Unknown, or Missing for a path that does not exist. Entry is the path inside a
    bundle and empty for a plain file. Variant is the Linux distribution of a PSMP package.
    .PARAMETER Path
    One or more files or folders to look at.
    .EXAMPLE
    Get-PASMediaInventory -Path D:\CyberArkMedia | Format-Table Component, Version, Variant, Name
    .EXAMPLE
    'D:\CyberArkMedia', 'D:\Licenses\license.xml' | Get-PASMediaInventory | Where-Object Component -eq 'Unknown'

    Shows the files that were not recognised.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [string[]]$Path
    )

    begin {
        $items = New-Object System.Collections.ArrayList
        $longPaths = Test-PASLongPathsEnabled
    }

    process {
        # Breadth-first walk. Each queue entry is a path and its depth below the path that was given.
        $queue = New-Object System.Collections.Queue
        foreach ($start in $Path) {
            if (-not $start) {
                continue
            }
            foreach ($issue in @(Get-PASMediaRootIssues -Path $start)) {
                [void]$items.Add($issue)
            }
            $tooLong = Get-PASMediaTooLongIssue -Path $start -Folder ($start -notmatch '(?i)\.(zip|xml|exe|key)$') -LongPaths $longPaths
            if ($tooLong) {
                [void]$items.Add($tooLong)
                continue
            }
            $queue.Enqueue(@{ Path = $start; Depth = 0 })
        }
        while ($queue.Count) {
            $next = $queue.Dequeue()
            $current = [string]$next.Path

            if (Test-Path -LiteralPath $current -PathType Container) {
                if ($next.Depth -ge 4) {
                    continue
                }
                $problems = $null
                $children = @(Get-ChildItem -LiteralPath $current -Force -ErrorAction SilentlyContinue -ErrorVariable problems)
                if ($problems) {
                    # Never drop a folder in silence: say that it could not be read, and why.
                    $text = 'This folder could not be read completely: ' + ($problems[0].Exception.Message -split "`n")[0]
                    [void]$items.Add((New-PASMediaPathIssue -Path $current -Reason 'Unreadable' -Level 'Error' -Message $text))
                }
                foreach ($child in $children) {
                    # Links and junctions are not followed.
                    if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                        continue
                    }
                    $tooLong = Get-PASMediaTooLongIssue -Path $child.FullName -Folder $child.PSIsContainer -LongPaths $longPaths
                    if ($tooLong) {
                        [void]$items.Add($tooLong)
                        continue
                    }
                    $queue.Enqueue(@{ Path = $child.FullName; Depth = $next.Depth + 1 })
                }
                continue
            }

            $name = [IO.Path]::GetFileName($current)
            if (-not (Test-Path -LiteralPath $current -PathType Leaf)) {
                [void]$items.Add((New-PASMediaItem -Path $current -Entry '' -Component 'Missing' -Name $name -Container 'File'))
                continue
            }

            $kind = Get-PASMediaClassification $name
            if ($kind -eq 'Ignore') {
                continue
            }
            if ($kind -ne 'Unknown') {
                [void]$items.Add((New-PASMediaItem -Path $current -Entry '' -Component $kind -Name $name -Container 'File'))
                continue
            }
            # An unknown ZIP may be a bundle that contains installers.
            if ($name -match '(?i)\.zip$') {
                $inner = @(Get-PASZipMedia -Path $current)
                if ($inner.Count) {
                    foreach ($item in $inner) {
                        [void]$items.Add($item)
                    }
                    continue
                }
            }
            # Other files are only listed when they could be media at all.
            if ($name -match '(?i)\.(zip|xml|key|exe|msi|rpm|deb|tar|gz)$') {
                [void]$items.Add((New-PASMediaItem -Path $current -Entry '' -Component 'Unknown' -Name $name -Container 'File'))
            }
        }
    }

    end {
        # The same installer as a plain file and inside a bundle is one choice, not two: keep the plain file.
        $plain = @{}
        foreach ($item in $items) {
            if (-not $item.Entry) {
                $plain[($item.Component + '|' + $item.Name).ToLowerInvariant()] = $true
            }
        }
        return @($items.ToArray() | Where-Object {
                -not $_.Entry -or -not $plain.ContainsKey(($_.Component + '|' + $_.Name).ToLowerInvariant())
            })
    }
}
