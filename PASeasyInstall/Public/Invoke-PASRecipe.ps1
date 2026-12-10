function Invoke-PASRecipe {
    <#
    .SYNOPSIS
    Runs one shipped PowerShell recipe on the current target machine without a deployment controller.
    .DESCRIPTION
    Execute from an elevated target PowerShell session with the module and required vendor media present.
    Parameters are the native recipe parameters. This command does not acquire deployment locks or reconcile
    earlier actions: use only on an idle target after checking actual state. Do not retry key installation
    or registration blindly. Never store plaintext credentials in configuration or command history.
    .EXAMPLE
    Invoke-PASRecipe -Recipe 'WindowsComponent/Task.ps1' -Parameters @{Stage='Preflight'; Settings=$settings}
    #>
    [CmdletBinding(SupportsShouldProcess=$true)]
    param([Parameter(Mandatory)][string]$Recipe, [hashtable]$Parameters=@{})
    $root = Join-Path (Get-PASModuleRoot) 'Recipes'
    $path = Assert-PASProjectPath $root $Recipe
    if ([IO.Path]::GetExtension($path) -ne '.ps1') { throw 'Use this command for shipped PowerShell recipes only. Bash recipes run on their Linux target.' }
    if (-not $PSCmdlet.ShouldProcess($env:COMPUTERNAME, "Execute recipe $Recipe on the local machine")) { return }
    $payload = Get-PASRecipePayload $path
    if ($payload.Files.Count -gt 1) {
        $command = [scriptblock]::Create($payload.Text)
        & $command @Parameters
    } else {
        & $path @Parameters
    }
}
