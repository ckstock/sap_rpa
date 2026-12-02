$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$program=Get-ChildItem -Path (Join-Path $root '*\SapWebLauncher\Program.cs') -File | Select-Object -First 1
$source=[IO.File]::ReadAllText($program.FullName)
$match=[regex]::Match($source,'Function SessionLooksReady\(candidate\)[\s\S]*?End Function')
if (-not $match.Success) { throw 'SessionLooksReady source not found.' }
$fixture=@'
Dim detail
Class FakeInfo
   Public User, Transaction
   Private Sub Class_Initialize
      User="TEST_USER"
      Transaction="SESSION_MANAGER"
   End Sub
End Class
Class FakeCommand
End Class
Class FakeSession
   Public Info, Mode
   Private Sub Class_Initialize
      Set Info = New FakeInfo
      Mode="ready"
   End Sub
   Public Function findById(id)
      If id="wnd[0]/tbar[0]/okcd" Then
         Set findById=New FakeCommand
      ElseIf Mode="modal" And id="wnd[1]" Then
         Set findById=New FakeCommand
      ElseIf Mode="takeover" And id="wnd[1]/usr/radMULTI_LOGON_OPT1" Then
         Set findById=New FakeCommand
      Else
         Err.Raise 619, "fake SAP", "Control not found"
      End If
   End Function
End Class
Dim session
Set session=New FakeSession
If Not SessionLooksReady(session) Then WScript.Echo "FAIL missing modal must not reject ready session":WScript.Quit 1
session.Mode="modal"
If SessionLooksReady(session) Then WScript.Echo "FAIL modal must block execution":WScript.Quit 2
session.Mode="takeover"
detail=""
If SessionLooksReady(session) Then WScript.Echo "FAIL takeover must block execution":WScript.Quit 3
If InStr(detail,"MULTI_LOGON_PENDING")=0 Then WScript.Echo "FAIL takeover marker missing":WScript.Quit 4
WScript.Echo "SAP_SESSION_READY_MODAL_REGRESSION_PASS"
'@
$path=Join-Path $env:TEMP ('sap-probe-mock-'+[Guid]::NewGuid().ToString('N')+'.vbs')
try {
    [IO.File]::WriteAllText($path,$match.Value+"`r`n"+$fixture,[Text.Encoding]::Unicode)
    & "$env:windir\SysWOW64\cscript.exe" //T:10 //nologo $path
    if ($LASTEXITCODE -ne 0) { throw "SAP session mock failed: exit=$LASTEXITCODE" }
} finally { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
