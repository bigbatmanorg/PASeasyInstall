# Entry script of one upload process. The run controller starts it (Invoke-PASIsolatedUpload) with:
# powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File <this file> -Job <xml> -Envelope <json> -ErrorFile <path>
# It uploads one file through its own PowerShell session, so a crash of Windows PowerShell remoting ends this
# process, not the controller. Exit code 0: uploaded. Exit code 1: an ordinary error, written to -ErrorFile.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Job, [Parameter(Mandatory)][string]$Envelope, [Parameter(Mandatory)][string]$ErrorFile)
$ErrorActionPreference = 'Stop'
try {
    $module = Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'PASeasyInstall.psd1') -Force -PassThru
    & $module {
        param($jobPath, $envelopePath)
        $work = Import-Clixml -LiteralPath $jobPath
        $auth = Read-PASEnvelope $envelopePath
        try {
            Copy-PASAdapterFile -Target $work.Target -Credentials $auth.Credentials -LocalPath $work.LocalPath -RemotePath $work.RemotePath -InProcess
        } finally {
            Clear-PASConnections
        }
    } $Job $Envelope
} catch {
    [IO.File]::WriteAllText($ErrorFile, [string]$_.Exception.Message, (New-Object Text.UTF8Encoding($false)))
    exit 1
}
exit 0
