param([string]$RuntimeRoot='D:\RPA', [string]$OutputDirectory, [string]$Plant='4011', [switch]$Diagnostic)
$ErrorActionPreference='Continue'
$runnerProcess=Get-Process -Id $PID
[pscustomobject]@{Pid=$PID;StartedUtcTicks=$runnerProcess.StartTime.ToUniversalTime().Ticks} | ConvertTo-Json | Out-File -LiteralPath (Join-Path $OutputDirectory 'probe-runner-process.json') -Encoding ascii
if ($Diagnostic) {
    & "$env:windir\SysWOW64\cscript.exe" //T:20 //nologo (Join-Path $PSScriptRoot 'alv-recovery-probe\session-diagnostic.vbs') *> (Join-Path $OutputDirectory 'sap-session-diagnostic.log')
    exit $LASTEXITCODE
}
$dll=Join-Path $PSScriptRoot 'alv-recovery-probe\bin\Release\net8.0-windows\AlvRecoveryProbe.dll'
$arguments='"'+$dll+'" --maintenance-window "'+$RuntimeRoot+'" '+$Plant
$process=Start-Process -FilePath (Join-Path $RuntimeRoot '.dotnet\dotnet.exe') -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $OutputDirectory 'readonly-recovery-probe.log') -RedirectStandardError (Join-Path $OutputDirectory 'readonly-recovery-probe.err.log')
$null=$process.Handle
[pscustomobject]@{Pid=$process.Id;StartedUtcTicks=$process.StartTime.ToUniversalTime().Ticks} | ConvertTo-Json | Out-File -LiteralPath (Join-Path $OutputDirectory 'probe-child-process.json') -Encoding ascii
if (-not $process.WaitForExit(900000)) {
    & "$env:windir\System32\taskkill.exe" /PID $process.Id /T /F | Out-Null
    $code=124
} else { $process.Refresh(); $code=$process.ExitCode }
if ($null -eq $code) { $code=125 }
$code | Out-File -LiteralPath (Join-Path $OutputDirectory 'probe-exit.txt') -Encoding ascii
exit $code
