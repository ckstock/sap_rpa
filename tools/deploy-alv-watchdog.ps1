param([string]$RuntimeRoot = 'D:\RPA', [string]$ProbePlant = '4011', [switch]$ConfirmMaintenance, [string]$VerifiedProbeDirectory='', [string]$ReleaseId='')

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# Reject an old UAC request that could otherwise be approved after its caller has gone away.
if ($ReleaseId -cne 'alv-all-excel-20261202') { throw 'Release not confirmed. Use -ReleaseId alv-all-excel-20261202 for this revision.' }
if (-not $ConfirmMaintenance) { throw 'Maintenance not confirmed. Rerun explicitly with -ConfirmMaintenance from an elevated marcus PowerShell.' }
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'An elevated marcus PowerShell is required.'
}
if ($identity.Name -ine 'SR-FIN-MANAG-01\marcus') { throw 'Run as marcus, not another admin: SAP credentials are user-protected.' }
$root = [IO.Path]::GetFullPath($RuntimeRoot).TrimEnd('\')
$repo = Join-Path $root 'RpaProject'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = Join-Path $root "deployment-backups\$stamp-alv-watchdog"
New-Item -ItemType Directory -Force -Path $backup | Out-Null
$log = Join-Path $backup 'deployment.log'
Start-Transcript -LiteralPath $log | Out-Null
$monitorLock = $null
$tasks = @()
$changed = $false
$stopped = $false
$succeeded = $false
$probeExit = -1
$probeTaskName = ''
$exe = Join-Path $root 'bin\SapWebLauncher.exe'
$dotnet = Join-Path $root '.dotnet\dotnet.exe'
$candidate = Get-ChildItem -Path (Join-Path $repo '*\SapWebLauncher\bin\Release\net8.0-windows\SapWebLauncher.dll') -File
if (@($candidate).Count -ne 1) { throw 'Exactly one Release DLL is required.' }
$build = $candidate.DirectoryName
$scripts = Get-ChildItem -Path (Join-Path $repo '*\transactions\sap_alv_export_helper.vbs') -File
if (@($scripts).Count -ne 1) { throw 'Exactly one source transaction directory is required.' }
$files = @([pscustomobject]@{ Source = $candidate.FullName; Relative = 'bin\SapWebLauncher.dll' })
foreach ($file in Get-ChildItem -LiteralPath $scripts.DirectoryName -Filter '*.vbs' -File) {
    $files += [pscustomobject]@{ Source = $file.FullName; Relative = "transactions\$($file.Name)" }
}
$doc = Get-ChildItem -LiteralPath $repo -Filter 'SapRpa_V2_*.html' -File | Select-Object -First 1
$files += [pscustomobject]@{ Source = $doc.FullName; Relative = $doc.Name }
$probe = Join-Path $repo 'tools\alv-recovery-probe\bin\Release\net8.0-windows\AlvRecoveryProbe.dll'

function Get-Queue { Invoke-RestMethod 'http://127.0.0.1:8080/api/queue/status' -TimeoutSec 8 }
function Stop-Api {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='SapWebLauncher.exe'" |
        Where-Object { $_.ExecutablePath -ieq $exe -and $_.CommandLine -match '(^|\s)--serve(\s|$)' })
    foreach ($p in $procs) { Stop-Process -Id $p.ProcessId -Force }
    foreach ($p in $procs) {
        $process = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
        if ($process -and -not $process.WaitForExit(10000)) { throw "API did not stop: $($p.ProcessId)" }
    }
}
function Wait-Api([string]$ExpectedMode) {
    for ($i=0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 1
        try {
            $h = Invoke-RestMethod 'http://127.0.0.1:8080/api/health' -TimeoutSec 2
            $q = Get-Queue
            if ($h.ok -and $h.runtimeRoot -ieq $root -and $q.mode -eq $ExpectedMode) { return $h }
        } catch { }
    }
    throw "API health/mode check failed: expected=$ExpectedMode"
}
function Start-MaintenanceApi {
    $old = $env:SAP_RPA_DISABLE_QUEUE
    $oldHome = $env:SAP_RPA_HOME
    try {
        $env:SAP_RPA_DISABLE_QUEUE = '1'
        $env:SAP_RPA_HOME = $root
        Start-Process -FilePath $exe -ArgumentList '--serve' -WorkingDirectory $root -WindowStyle Hidden | Out-Null
    } finally { $env:SAP_RPA_DISABLE_QUEUE=$old; $env:SAP_RPA_HOME=$oldHome }
    Wait-Api 'disabled' | Out-Null
}
function Restore-Tasks {
    foreach ($state in $tasks) {
        if ($state.Enabled) { Enable-ScheduledTask -TaskName $state.Name | Out-Null }
    }
}
function Remove-ProbeTask {
    if ($probeTaskName) {
        # Stop only the receipt-identified runner, never an unrelated PowerShell or Excel process.
        foreach($receiptName in @('probe-child-process.json','probe-runner-process.json')) {
        $receipt=Join-Path $backup $receiptName
        if(Test-Path -LiteralPath $receipt) {
            $record=Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
            $process=Get-Process -Id ([int]$record.Pid) -ErrorAction SilentlyContinue
            if($process -and $process.StartTime.ToUniversalTime().Ticks -eq [long]$record.StartedUtcTicks) {
                & "$env:windir\System32\taskkill.exe" /PID $process.Id /T /F | Out-Null
                if(-not $process.WaitForExit(10000)){throw 'Maintenance probe runner did not stop.'}
            }
        }
        }
        $task=Get-ScheduledTask -TaskName $probeTaskName -ErrorAction SilentlyContinue
        if ($task) {
            if ($task.State -eq 'Running') { Stop-ScheduledTask -TaskName $probeTaskName }
            Unregister-ScheduledTask -TaskName $probeTaskName -Confirm:$false
        }
    }
}
function Start-NormalApi {
    # The existing interactive task starts the API in marcus' limited desktop session.
    Restore-Tasks
    Start-ScheduledTask -TaskName 'SAP_RPA_AutoStart'
    Wait-Api 'serial' | Out-Null
}

try {
    if (-not (Test-Path -LiteralPath $probe)) { throw 'Build the maintenance probe before deployment.' }
    $q = Get-Queue
    if ($q.runningRunId -or [int]$q.queuedCount -ne 0) { throw 'Queue must be idle before maintenance.' }
    if ((Get-FileHash -LiteralPath (Join-Path $build 'SapWebLauncher.deps.json')).Hash -ne
        (Get-FileHash -LiteralPath (Join-Path $root 'bin\SapWebLauncher.deps.json')).Hash) {
        throw 'Dependency manifest differs; this DLL-only deployment is not applicable.'
    }
    foreach ($name in @('SAP_RPA_AutoStart','SAP_RPA_StartupMonitor')) {
        $task = Get-ScheduledTask -TaskName $name
        if ($task.Principal.UserId -notmatch '(?i)(^|\\)marcus$' -or $task.Principal.LogonType -ne 'Interactive') {
            throw "Unexpected task principal/logon mode: $name"
        }
        $tasks += [pscustomobject]@{Name=$name; Enabled=[bool]$task.Settings.Enabled; Running=($task.State -eq 'Running')}
        Export-ScheduledTask -TaskName $name | Out-File -LiteralPath (Join-Path $backup "$name.xml") -Encoding Unicode
    }
    foreach ($entry in $files) {
        $target=Join-Path $root $entry.Relative
        if (-not (Test-Path -LiteralPath $target)) { throw "Missing formal file: $target" }
        $entry | Add-Member NoteProperty Hash (Get-FileHash -LiteralPath $entry.Source -Algorithm SHA256).Hash
        $destination=Join-Path $backup $entry.Relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath $target -Destination $destination
        if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $destination).Hash) { throw 'Backup hash mismatch.' }
    }
    $files | ConvertTo-Json -Depth 4 | Out-File -LiteralPath (Join-Path $backup 'manifest.json') -Encoding utf8
    foreach ($state in $tasks) {
        Disable-ScheduledTask -TaskName $state.Name | Out-Null
        if ($state.Running) { Stop-ScheduledTask -TaskName $state.Name }
    }
    Start-Sleep -Seconds 2
    $monitorLock=[IO.File]::Open((Join-Path $root 'logs\sap-rpa-startup-monitor.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $q=Get-Queue
    if ($q.runningRunId -or [int]$q.queuedCount -ne 0) { throw 'A task arrived before maintenance; no API stopped.' }
    Stop-Api
    $stopped=$true
    Start-MaintenanceApi
    # Remove old elevated probe SAP sessions before starting the limited-token GUI validation.
    # The cleanup probe verifies a fresh SID/client/user snapshot and never logs in or exports.
    $cleanupArgs='"'+$probe+'" --cleanup-visible-sessions "'+$root+'" '+$ProbePlant
    $cleanupProcess=Start-Process -FilePath $dotnet -ArgumentList $cleanupArgs -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $backup 'session-preflight.log') -RedirectStandardError (Join-Path $backup 'session-preflight.err.log')
    $null=$cleanupProcess.Handle
    if(-not $cleanupProcess.WaitForExit(60000)) {
        & "$env:windir\System32\taskkill.exe" /PID $cleanupProcess.Id /T /F | Out-Null
        throw 'SAP session preflight exceeded its deadline; no formal files replaced.'
    }
    $cleanupProcess.Refresh()
    if($cleanupProcess.ExitCode -ne 0) {
        Get-Content -LiteralPath (Join-Path $backup 'session-preflight.err.log') -Tail 8
        throw 'SAP session preflight refused cleanup; no formal files replaced.'
    }
    Get-Content -LiteralPath (Join-Path $backup 'session-preflight.log') -Tail 8
    if ($VerifiedProbeDirectory) {
        $proof=[IO.Path]::GetFullPath($VerifiedProbeDirectory).TrimEnd('\')
        $approved=[IO.Path]::GetFullPath((Join-Path $root 'deployment-backups')).TrimEnd('\')+'\'
        if (-not $proof.StartsWith($approved,[StringComparison]::OrdinalIgnoreCase)) { throw 'Probe evidence must be under deployment-backups.' }
        $evidence=Join-Path $proof 'readonly-recovery-probe.log'
        if ((Get-Item -LiteralPath $evidence).LastWriteTime -lt (Get-Date).AddMinutes(-30)) { throw 'Probe evidence is too old.' }
        $evidenceText=[Text.Encoding]::GetEncoding(936).GetString([IO.File]::ReadAllBytes($evidence))
        if ($evidenceText -notmatch 'ALV_RECOVERY_READONLY_E2E_PASS' -or $evidenceText -notmatch 'READONLY_EXPORT_VALIDATED index=1' -or $evidenceText -notmatch 'READONLY_EXPORT_VALIDATED index=2') { throw 'Missing full read-only recovery evidence.' }
        $proofFiles=@(Get-Content -LiteralPath (Join-Path $proof 'manifest.json') -Raw | ConvertFrom-Json)
        foreach($entry in $files) {
            $match=@($proofFiles|Where-Object {$_.Relative -eq $entry.Relative -and $_.Source -eq $entry.Source -and $_.Hash -eq $entry.Hash})
            if($match.Count -ne 1){throw "Candidate differs from the validated probe: $($entry.Relative)"}
        }
        $probeExit=0
        Copy-Item -LiteralPath $evidence -Destination (Join-Path $backup 'readonly-recovery-probe.log')
        Write-Host "Reusing recent completed SAP recovery probe after exact candidate hash verification: $proof"
    } else {
    Write-Host 'Read-only SAP export/recovery validation started. This does not click SAP save.'
    Write-Host "Progress log: $backup\readonly-recovery-probe.log"
    $runner=Join-Path $repo 'tools\run-alv-recovery-probe.ps1'
    $arguments='-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "'+$runner+'" -RuntimeRoot "'+$root+'" -OutputDirectory "'+$backup+'" -Plant '+$ProbePlant
    # SAP and Excel automation must have the same limited desktop token as the formal API.
    $probeTaskName='SAP_RPA_ALVProbe_'+[Guid]::NewGuid().ToString('N')
    $action=New-ScheduledTaskAction -Execute "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $arguments -WorkingDirectory $root
    $principal=New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel Limited
    $settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 16) -Hidden
    Register-ScheduledTask -TaskName $probeTaskName -Action $action -Principal $principal -Settings $settings | Out-Null
    Start-ScheduledTask -TaskName $probeTaskName
    $exitPath=Join-Path $backup 'probe-exit.txt'
    $watch=[Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $exitPath) -or (Get-ScheduledTask -TaskName $probeTaskName).State -eq 'Running') {
        Start-Sleep -Seconds 5
        Write-Host ("Maintenance validation running: {0:N0}s" -f $watch.Elapsed.TotalSeconds)
        Get-Content -LiteralPath (Join-Path $backup 'readonly-recovery-probe.log') -Tail 1 -ErrorAction SilentlyContinue
        if ($watch.Elapsed.TotalSeconds -gt 930) {
            throw 'Maintenance validation exceeded its deadline.'
        }
        if($watch.Elapsed.TotalSeconds -gt 20 -and (Get-ScheduledTask -TaskName $probeTaskName).State -ne 'Running' -and -not (Test-Path -LiteralPath $exitPath)) {
            throw "Maintenance probe task stopped without an exit receipt; task result=$((Get-ScheduledTaskInfo -TaskName $probeTaskName).LastTaskResult)"
        }
    }
    Remove-ProbeTask
    if(-not (Test-Path -LiteralPath $exitPath)){throw 'Probe exit status file was not created.'}
    $exitText=(Get-Content -LiteralPath $exitPath -Raw).Trim()
    if($exitText -notmatch '^-?\d+$'){throw 'Probe exit status is missing or invalid.'}
    $probeExit=[int]$exitText
    }
    if ($probeExit -ne 0) {
        Get-Content -LiteralPath (Join-Path $backup 'readonly-recovery-probe.err.log') -Tail 8 -ErrorAction SilentlyContinue
        Get-Content -LiteralPath (Join-Path $backup 'readonly-recovery-probe.log') -Tail 12 -ErrorAction SilentlyContinue
        throw "Read-only SAP recovery probe failed: exit=$probeExit. No formal files were replaced."
    }
    $q=Get-Queue
    if ($q.runningRunId) { throw 'Maintenance queue unexpectedly executed a run.' }
    Stop-Api
    $changed=$true
    foreach ($entry in $files) {
        if ((Get-FileHash -LiteralPath $entry.Source -Algorithm SHA256).Hash -ne $entry.Hash) { throw "Candidate changed: $($entry.Source)" }
        $target=Join-Path $root $entry.Relative
        Copy-Item -LiteralPath $entry.Source -Destination $target -Force
        if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $entry.Hash) { throw "Deployed hash mismatch: $target" }
    }
    Start-NormalApi
    if ($monitorLock) { $monitorLock.Dispose(); $monitorLock=$null }
    foreach ($state in $tasks) { if ($state.Name -eq 'SAP_RPA_StartupMonitor' -and $state.Running) { Start-ScheduledTask -TaskName $state.Name } }
    $succeeded=$true
    [pscustomobject]@{Result='DEPLOYED'; ProbeExit=$probeExit; FormalHash=(Get-FileHash -LiteralPath (Join-Path $root 'bin\SapWebLauncher.dll')).Hash; Backup=$backup; PersistentData='preserved'; Log=$log} | Format-List
} catch {
    $failure=$_.Exception.Message
    Write-Host "DEPLOYMENT_FAILED: $failure"
    try {
        Remove-ProbeTask
        if ($stopped) {
            Stop-Api
            if ($changed) {
                foreach ($entry in $files) { Copy-Item -LiteralPath (Join-Path $backup $entry.Relative) -Destination (Join-Path $root $entry.Relative) -Force }
            }
            Start-NormalApi
        }
    } catch { Write-Host "ROLLBACK_NEEDS_ATTENTION: $($_.Exception.Message)" }
} finally {
    Remove-ProbeTask
    if ($monitorLock) { $monitorLock.Dispose() }
    Restore-Tasks
    foreach ($state in $tasks) { if ($state.Running -and $state.Enabled -and $state.Name -eq 'SAP_RPA_StartupMonitor') { Start-ScheduledTask -TaskName $state.Name -ErrorAction Continue } }
    [pscustomobject]@{Success=$succeeded;ProbeExit=$probeExit;Backup=$backup;Log=$log} | ConvertTo-Json | Out-File -LiteralPath (Join-Path $backup 'result.json') -Encoding utf8
    Stop-Transcript | Out-Null
}
if (-not $succeeded) { exit 1 }
