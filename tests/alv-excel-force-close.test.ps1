$ErrorActionPreference='Stop'
$directory=(Get-ChildItem -Path (Join-Path (Split-Path -Parent $PSScriptRoot) '*\transactions\sap_alv_export_helper.vbs') -File | Select-Object -First 1).DirectoryName
$source=[IO.File]::ReadAllText((Join-Path $directory 'sap_alv_export_helper.vbs'))
$function=[regex]::Match($source,'Function AlvForceCloseExportedExcelProcess\(filePath\)[\s\S]*?End Function').Value
if(-not $function){throw 'Missing forced close helper'}
$function=$function.Replace('Set network = CreateObject("WScript.Network")','Set network = fixtureNetwork').Replace('Set wmi = GetObject("winmgmts:\\.\root\cimv2")','Set wmi = fixtureWmi')
$function=$function.Replace('On Error Resume Next','On Error GoTo 0')
$function=$function.Replace('Set scripts = wmi.ExecQuery','scripts = wmi.ExecQuery').Replace('Set candidates = wmi.ExecQuery','candidates = wmi.ExecQuery')
$fixture=@'
Dim fixtureNetwork, fixtureWmi, fixtureTarget, otherSession, otherUser, outsideRoot, scenario
Class TestNetwork
   Public UserName, UserDomain
End Class
Class TestScript
   Public SessionId, CommandLine
End Class
Class TestExcel
   Public SessionId, CommandLine, ProcessId, Running, OwnerName
   Public Function GetOwner(ByRef user, ByRef domain)
      user=OwnerName
      domain="TESTHOST"
      GetOwner=0
   End Function
   Public Function Terminate()
      Running=False
      Terminate=0
   End Function
End Class
Class TestWmi
   Public Script, Target
   Public Function ExecQuery(query)
      If InStr(query,"cscript.exe")>0 Then
         ExecQuery=Array(Script)
      ElseIf Target.Running Then
         ExecQuery=Array(Target)
      Else
         ExecQuery=Array()
      End If
   End Function
End Class
Set fixtureNetwork=New TestNetwork
fixtureNetwork.UserName="robot"
fixtureNetwork.UserDomain="TESTHOST"
Set fixtureWmi=New TestWmi
Set fixtureWmi.Script=New TestScript
fixtureWmi.Script.SessionId=2
fixtureWmi.Script.CommandLine="cscript.exe " & Chr(34) & WScript.ScriptFullName & Chr(34)
fixtureTarget="D:\RPA\" & ChrW(&H4E34) & ChrW(&H65F6) & ChrW(&H6587) & ChrW(&H4EF6) & "\ALV" & ChrW(&H672C) & ChrW(&H5730) & ChrW(&H6682) & ChrW(&H5B58) & "\test.xlsx"
For scenario=0 To 4
   Set fixtureWmi.Target=New TestExcel
   fixtureWmi.Target.SessionId=2
   fixtureWmi.Target.ProcessId=123
   fixtureWmi.Target.Running=True
   fixtureWmi.Target.OwnerName="robot"
   fixtureWmi.Target.CommandLine="EXCEL.EXE " & Chr(34) & fixtureTarget & Chr(34)
   If scenario=1 Then fixtureWmi.Target.SessionId=3
   If scenario=2 Then fixtureWmi.Target.OwnerName="another-user"
   If scenario=4 Then fixtureWmi.Target.CommandLine="EXCEL.EXE " & Chr(34) & "C:\older-export.xlsx" & Chr(34)
   If scenario=3 Then
      fixtureWmi.Target.CommandLine="EXCEL.EXE " & Chr(34) & "C:\unrelated.xlsx" & Chr(34)
      If AlvForceCloseExportedExcelProcess("C:\unrelated.xlsx") Then WScript.Quit 4
   Else
      result=AlvForceCloseExportedExcelProcess(fixtureTarget)
      If (scenario=0 Or scenario=4) And (Not result Or fixtureWmi.Target.Running) Then WScript.Quit 1
      If (scenario=1 Or scenario=2) And Not fixtureWmi.Target.Running Then WScript.Quit 2
   End If
Next
WScript.Echo "EXCEL_FORCE_CLOSE_SCOPE_PASS"
'@
$path=Join-Path $env:TEMP ('excel-force-close-'+[Guid]::NewGuid().ToString('N')+'.vbs')
try {
   [IO.File]::WriteAllText($path,$function+"`r`n"+$fixture,[Text.Encoding]::Unicode)
   $output=& "$env:windir\SysWOW64\cscript.exe" //T:8 //nologo $path 2>&1
   $exit=$LASTEXITCODE
   $output | Write-Output
   if($exit -ne 0 -or ($output -join "`n") -notmatch 'EXCEL_FORCE_CLOSE_SCOPE_PASS'){throw "Force close isolation test failed: $exit"}
} finally {Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue}
