$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$directory=(Get-ChildItem -Path (Join-Path $root '*\transactions\sap_alv_export_helper.vbs') -File|Select-Object -First 1).DirectoryName
$fixture=@'
Dim fixtureExcel
Class TestWorkbook
   Public FullName, WasClosed
   Public Sub Close(saveChanges)
      WasClosed=True
   End Sub
End Class
Class TestWorkbooks
   Public Target, Other
   Private Sub Class_Initialize
      Set Target=New TestWorkbook
      Target.FullName="C:\watchdog-test\target.xlsx"
      Target.WasClosed=False
      Set Other=New TestWorkbook
      Other.FullName="C:\watchdog-test\unrelated.xlsx"
      Other.WasClosed=False
   End Sub
   Public Property Get Count
      Count=2
   End Property
   Public Function Item(index)
      If index=1 Then Set Item=Target Else Set Item=Other
   End Function
End Class
Class TestExcel
   Public Workbooks, DisplayAlerts, QuitCalled
   Private Sub Class_Initialize
      Set Workbooks=New TestWorkbooks
      QuitCalled=False
   End Sub
   Public Sub Quit
      QuitCalled=True
   End Sub
End Class
Function ExportedWorkbookIsOpen(filePath)
   ExportedWorkbookIsOpen=True
End Function
Function AlvExportedWorkbookIsOpen(filePath)
   AlvExportedWorkbookIsOpen=True
End Function
Sub ScheduleExcelCloseHelper(filePath)
End Sub
Sub Fail(message,code)
   WScript.Echo "FAIL: " & message
   WScript.Quit 1
End Sub
Set fixtureExcel=New TestExcel
'@
foreach($file in @('ZFI072A.vbs','ZFI072N.vbs','sap_alv_export_helper.vbs')) {
    $name=if($file -eq 'sap_alv_export_helper.vbs'){'AlvCloseExportedExcelWorkbook'}else{'CloseExportedExcelWorkbook'}
    $text=[IO.File]::ReadAllText((Join-Path $directory $file))
    $match=[regex]::Match($text,'Function '+$name+'\(filePath\)[\s\S]*?End Function')
    if(-not $match.Success){throw "Missing close function: $file"}
    $function=$match.Value.Replace('Set excelApp = GetObject(, "Excel.Application")','Set excelApp = fixtureExcel')
    $assert="`r`nIf Not $name(`"C:\watchdog-test\target.xlsx`") Then WScript.Echo `"FAIL: stale process command line must not override a successful workbook close`": WScript.Quit 2`r`n"+
        "If Not fixtureExcel.Workbooks.Target.WasClosed Then WScript.Quit 3`r`n"+
        "If fixtureExcel.Workbooks.Other.WasClosed Or fixtureExcel.QuitCalled Then WScript.Quit 4`r`n"+
        "WScript.Echo `"EXCEL_GRACEFUL_CLOSE_REGRESSION_PASS $file`"`r`n"
    $path=Join-Path $env:TEMP ('excel-close-mock-'+[Guid]::NewGuid().ToString('N')+'.vbs')
    try {
        [IO.File]::WriteAllText($path,$function+"`r`n"+$fixture+$assert,[Text.Encoding]::Unicode)
        & "$env:windir\SysWOW64\cscript.exe" //T:6 //nologo $path
        if($LASTEXITCODE -ne 0){throw "Excel close regression failed: $file"}
    } finally { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
}
