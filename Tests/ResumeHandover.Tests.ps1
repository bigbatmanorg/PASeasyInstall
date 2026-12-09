# Resume hands the run over to a new controller process. Resume-PASRun -Wait once read the run record before the
# new controller had written itself into it, saw the old final status (Interrupted) and returned at once while the
# installation went on. These tests use fake run records in a temporary data root; no server is involved.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
    $script:dataRoot = Join-Path $TestDrive 'data'
    function New-FakeRun {
        # Writes Runs\<id>\run.json with an old, dead controller and returns @{ Id; Directory; Record }.
        param([string]$Status = 'Interrupted')
        $id = [guid]::NewGuid().ToString('N')
        $directory = Join-Path (Join-Path $script:dataRoot 'Runs') $id
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        $record = [ordered]@{
            schemaVersion = 2
            id = $id
            name = 'ResumeFixture'
            status = $Status
            startedUtc = [DateTime]::UtcNow.AddMinutes(-30).ToString('o')
            finishedUtc = $null
            controllerPid = 4
            controllerStartedUtc = [DateTime]::UtcNow.AddMinutes(-30).ToString('o')
            currentComponent = ''
            message = 'The controller process ended without recording an outcome.'
        }
        Set-FakeRecord (Join-Path $directory 'run.json') $record
        return @{ Id = $id; Directory = $directory; Record = (Join-Path $directory 'run.json') }
    }
    function Set-FakeRecord {
        param([string]$Path, $Record)
        [IO.File]::WriteAllText($Path, ($Record | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    }
    function Invoke-Handover {
        param([string]$RunId, [int]$ControllerPid, [datetime]$StartedAfterUtc, [int]$TimeoutSeconds = 5)
        InModuleScope PASeasyInstall -Parameters @{
            RunId = $RunId
            DataRoot = $script:dataRoot
            ControllerPid = $ControllerPid
            StartedAfterUtc = $StartedAfterUtc
            TimeoutSeconds = $TimeoutSeconds
        } {
            param($RunId, $DataRoot, $ControllerPid, $StartedAfterUtc, $TimeoutSeconds)
            Wait-PASControllerHandover -RunId $RunId -DataRoot $DataRoot -ControllerPid $ControllerPid -StartedAfterUtc $StartedAfterUtc -TimeoutSeconds $TimeoutSeconds
        }
    }
}

Describe 'Wait-PASControllerHandover' {
    It 'returns true once the new controller has written itself into the run' {
        $run = New-FakeRun
        $launch = [DateTime]::UtcNow.AddSeconds(-1)
        $record = Get-Content -LiteralPath $run.Record -Raw | ConvertFrom-Json
        $record.status = 'Running'
        $record.controllerPid = $PID
        $record.controllerStartedUtc = [DateTime]::UtcNow.ToString('o')
        Set-FakeRecord $run.Record $record
        Invoke-Handover -RunId $run.Id -ControllerPid $PID -StartedAfterUtc $launch | Should -BeTrue
    }
    It 'keeps waiting while the run still names the old controller, as long as the new one runs' {
        $run = New-FakeRun
        $launch = [DateTime]::UtcNow.AddSeconds(-1)
        # This test's own process stands for a new controller that never writes the run: the wait ends at the deadline.
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Invoke-Handover -RunId $run.Id -ControllerPid $PID -StartedAfterUtc $launch -TimeoutSeconds 2 | Should -BeFalse
        $watch.Elapsed.TotalSeconds | Should -BeGreaterOrEqual 1.9
    }
    It 'returns false at once when the new controller process has already ended' {
        $run = New-FakeRun
        $launch = [DateTime]::UtcNow.AddSeconds(-1)
        $gone = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', 'exit 0' -WindowStyle Hidden -PassThru
        $gone.WaitForExit()
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Invoke-Handover -RunId $run.Id -ControllerPid $gone.Id -StartedAfterUtc $launch -TimeoutSeconds 30 | Should -BeFalse
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 5
    }
    It 'does not take an older record of the same process id for the new controller' {
        $run = New-FakeRun
        $record = Get-Content -LiteralPath $run.Record -Raw | ConvertFrom-Json
        $record.controllerPid = $PID
        $record.controllerStartedUtc = [DateTime]::UtcNow.AddMinutes(-10).ToString('o')
        Set-FakeRecord $run.Record $record
        Invoke-Handover -RunId $run.Id -ControllerPid $PID -StartedAfterUtc ([DateTime]::UtcNow.AddSeconds(-1)) -TimeoutSeconds 1 | Should -BeFalse
    }
}

Describe 'Resume-PASDeployment hands over before it returns' {
    It 'waits until the controller it started has written itself into the run' {
        $run = New-FakeRun
        InModuleScope PASeasyInstall -Parameters @{ RunId = $run.Id; DataRoot = $script:dataRoot } {
            param($RunId, $DataRoot)
            Mock Assert-PASWindowsController {}
            Mock Resolve-PASRetrySteps {}
            Mock Read-PASConfiguration { @{ components = @(); hosts = @{} } }
            Mock Resolve-PASLeaveOut { @() }
            Mock ConvertTo-PASControllerCredentialMap { @{} }
            Mock Save-PASEnvelope {}
            Mock Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 0; ProcessId = 4242 } }
            Mock Wait-PASControllerHandover { $true }
            Resume-PASDeployment -RunId $RunId -DataRoot $DataRoot -Confirm:$false | Should -Be $RunId
            Should -Invoke Wait-PASControllerHandover -Exactly 1 -ParameterFilter { $ControllerPid -eq 4242 -and $RunId -eq $RunId }
        }
    }
}
