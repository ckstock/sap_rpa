param([Parameter(Mandatory=$true)][string]$EvidenceDirectory)
$ErrorActionPreference='Stop'
trap {
    [IO.File]::WriteAllText('D:\RPA\logs\alv-completion-error.log', ($_ | Out-String), [Text.UTF8Encoding]::new($false))
    exit 1
}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
if($identity.Name -ine 'SR-FIN-MANAG-01\marcus' -or -not ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Elevated marcus required.'}
$root='D:\RPA'
$proof=[IO.Path]::GetFullPath($EvidenceDirectory).TrimEnd('\')
if(-not $proof.StartsWith($root+'\deployment-backups\',[StringComparison]::OrdinalIgnoreCase)){throw 'Evidence outside deployment backups.'}
if(Test-Path -LiteralPath (Join-Path $proof 'result.json')){throw 'Deployment already has a terminal result; do not finalize it again.'}
$log=Get-Content -LiteralPath (Join-Path $proof 'deployment.log') -Raw -Encoding UTF8
$hostMatch=[regex]::Match($log,'ID:\s*(\d+)')
if(-not $hostMatch.Success){throw 'Original deployment host is unknown.'}
if(Get-Process -Id ([int]$hostMatch.Groups[1].Value) -ErrorAction SilentlyContinue){throw 'Original host still exists; refuse concurrent finalization.'}
$evidence=Join-Path $proof 'readonly-recovery-probe.log'
if((Get-Item -LiteralPath $evidence).LastWriteTime -lt (Get-Date).AddMinutes(-30)){throw 'Validation evidence expired.'}
$text=[Text.Encoding]::GetEncoding(936).GetString([IO.File]::ReadAllBytes($evidence))
foreach($marker in @('ALV_RECOVERY_READONLY_E2E_PASS','READONLY_EXPORT_VALIDATED index=1','READONLY_EXPORT_VALIDATED index=2')){if(-not $text.Contains($marker)){throw 'Incomplete SAP validation.'}}
if((Get-Content -LiteralPath (Join-Path $proof 'probe-exit.txt') -Raw).Trim() -ne '0'){throw 'Validation did not pass.'}
if(Get-CimInstance Win32_Process -Filter "Name='dotnet.exe'" | Where-Object {$_.CommandLine -like '*AlvRecoveryProbe.dll*'}){throw 'Probe still running.'}
$files=Get-Content -LiteralPath (Join-Path $proof 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
foreach($entry in $files){
    $target=[IO.Path]::GetFullPath((Join-Path $root $entry.Relative))
    if(-not $target.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Target outside runtime root.'}
    if((Get-FileHash -LiteralPath $entry.Source).Hash -ne $entry.Hash){throw "Candidate changed: $($entry.Relative)"}
    if((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath (Join-Path $proof $entry.Relative)).Hash){throw "Formal file already changed: $($entry.Relative)"}
}
$tasks=@()
foreach($name in @('SAP_RPA_AutoStart','SAP_RPA_StartupMonitor')){
    [xml]$xml=Get-Content -LiteralPath (Join-Path $proof ($name+'.xml')) -Raw
    $tasks+= [pscustomobject]@{Name=$name;Enabled=($xml.Task.Settings.Enabled -ne 'false')}
    $task=Get-ScheduledTask -TaskName $name
    if($task.Principal.UserId -notmatch '(?i)(^|\\)marcus$' -or $task.Principal.LogonType -ne 'Interactive'){throw 'Unexpected task principal.'}
}
function Queue {Invoke-RestMethod 'http://127.0.0.1:8080/api/queue/status' -TimeoutSec 5}
function StopApi {
    foreach($p in Get-CimInstance Win32_Process -Filter "Name='SapWebLauncher.exe'" | Where-Object {$_.ExecutablePath -ieq ($root+'\bin\SapWebLauncher.exe') -and $_.CommandLine -match '(^|\s)--serve(\s|$)'}){
        Stop-Process -Id $p.ProcessId -Force
        $process=Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
        if($process -and -not $process.WaitForExit(10000)){throw 'API did not stop.'}
    }
}
function RestoreApi {
    foreach($state in $tasks){if($state.Enabled){Enable-ScheduledTask -TaskName $state.Name | Out-Null}}
    Start-ScheduledTask -TaskName 'SAP_RPA_AutoStart'
    for($i=0;$i -lt 40;$i++){
        Start-Sleep -Seconds 1
        try{if((Queue).mode -eq 'serial'){return}}catch{}
    }
    throw 'Normal serial API did not return.'
}
$q=Queue
if($q.mode -ne 'disabled' -or $q.runningRunId -or [int]$q.queuedCount -ne 0){throw 'Only an abandoned idle maintenance API can be finalized.'}
$lock=[IO.File]::Open(($root+'\logs\sap-rpa-startup-monitor.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
$changed=$false
$stopped=$false
$success=$false
Start-Transcript -LiteralPath (Join-Path $proof 'completion.log') | Out-Null
try{
    $q=Queue
    if($q.mode -ne 'disabled' -or $q.runningRunId -or [int]$q.queuedCount -ne 0){throw 'Queue changed; no files replaced.'}
    StopApi
    $stopped=$true
    $changed=$true
    foreach($entry in $files){
        if((Get-FileHash -LiteralPath $entry.Source).Hash -ne $entry.Hash){throw 'Candidate changed during finalization.'}
        $target=Join-Path $root $entry.Relative
        Copy-Item -LiteralPath $entry.Source -Destination $target -Force
        if((Get-FileHash -LiteralPath $target).Hash -ne $entry.Hash){throw 'Deployed hash mismatch.'}
    }
    RestoreApi
    $success=$true
    Write-Host 'VALIDATED_DEPLOYMENT_COMPLETED_NO_SAP_RERUN'
}catch{
    Write-Host "FINALIZATION_FAILED: $($_.Exception.Message)"
    if($stopped){
        StopApi
        if($changed){foreach($entry in $files){Copy-Item -LiteralPath (Join-Path $proof $entry.Relative) -Destination (Join-Path $root $entry.Relative) -Force}}
        RestoreApi
    }
}finally{
    $lock.Dispose()
    foreach($state in $tasks){if($state.Enabled){Enable-ScheduledTask -TaskName $state.Name | Out-Null}}
    if(($tasks | Where-Object {$_.Name -eq 'SAP_RPA_StartupMonitor'}).Enabled){Start-ScheduledTask -TaskName 'SAP_RPA_StartupMonitor'}
    [pscustomobject]@{Success=$success;ProbeExit=0;Backup=$proof;FormalHash=(Get-FileHash -LiteralPath ($root+'\bin\SapWebLauncher.dll')).Hash;Completion='Abandoned host finalized after exact candidate/evidence validation';CompletedAt=(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')} | ConvertTo-Json | Out-File -LiteralPath (Join-Path $proof 'result.json') -Encoding utf8
    Stop-Transcript | Out-Null
}
if(-not $success){exit 1}
