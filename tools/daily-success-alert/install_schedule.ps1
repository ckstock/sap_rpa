$ErrorActionPreference = 'Stop'
$taskName = 'SAP_RPA_DailySuccessRateAlert'
$expectedUser = 'SR-FIN-MANAG-01\marcus'
$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
if ($currentUser -ine $expectedUser) {
    throw "Run this installer as $expectedUser (the SAP credential owner), not $currentUser."
}
if ([TimeZoneInfo]::Local.GetUtcOffset((Get-Date)) -ne [TimeSpan]::FromHours(8)) {
    throw 'The server time zone must be UTC+08:00 for the 07:30 China-time schedule.'
}
$python = 'D:\software\Python314\python.exe'
$script = Join-Path $PSScriptRoot 'daily_alert.py'
if (-not (Test-Path -LiteralPath $python) -or -not (Test-Path -LiteralPath $script)) {
    throw 'Required Python runtime or alert script is missing.'
}
$old = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($old -and @($old.Actions | Where-Object { $_.Execute -ne $python -or $_.Arguments -ne ('"' + $script + '"') }).Count) {
    throw "An unrelated task already uses $taskName; no task was changed."
}
$action = New-ScheduledTaskAction -Execute $python -Argument ('"' + $script + '"') -WorkingDirectory $PSScriptRoot
$trigger = New-ScheduledTaskTrigger -Daily -At '07:30'
$principal = New-ScheduledTaskPrincipal -UserId $expectedUser -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Independent same-day success-rate alert: below 85 percent at 07:30 China time.' -Force | Out-Null
Get-ScheduledTask -TaskName $taskName | Select-Object TaskName, State, @{n='Account';e={$_.Principal.UserId}}, @{n='LogonType';e={$_.Principal.LogonType}}
Get-ScheduledTaskInfo -TaskName $taskName | Select-Object NextRunTime, LastTaskResult
Write-Host 'Installed. The marcus interactive session must remain logged on (disconnect is OK).'
