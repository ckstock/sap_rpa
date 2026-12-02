' Shared ALV export helper for SapWebLauncher transaction scripts.
' The caller must pass a ready SAP GUI session plus a unique export folder/name
' injected by SapWebLauncher.

On Error Resume Next

Function AlvCombinePath(folderPath, fileName)
   If Right(CStr(folderPath), 1) = "\" Then
      AlvCombinePath = CStr(folderPath) & CStr(fileName)
   Else
      AlvCombinePath = CStr(folderPath) & "\" & CStr(fileName)
   End If
End Function

Sub AlvFail(message, code)
   WScript.Echo "STATUS_TYPE=E"
   WScript.Echo "STATUS_TEXT=" & message
   WScript.Echo "ERROR=" & message
   WScript.Echo "ERROR: " & message
   WScript.Quit code
End Sub

Function AlvObjectExists(sapSession, id)
   Dim obj
   Err.Clear
   Set obj = sapSession.findById(CStr(id))
   AlvObjectExists = (Err.Number = 0 And IsObject(obj))
   Err.Clear
End Function

Function AlvEnsureFolderExists(folderPath)
   Dim fso, parentPath
   On Error Resume Next
   AlvEnsureFolderExists = False
   folderPath = Trim(CStr(folderPath))
   If folderPath = "" Then Exit Function
   Set fso = CreateObject("Scripting.FileSystemObject")
   If fso.FolderExists(folderPath) Then
      AlvEnsureFolderExists = True
      Exit Function
   End If
   parentPath = fso.GetParentFolderName(folderPath)
   If parentPath <> "" And Not fso.FolderExists(parentPath) Then
      If Not AlvEnsureFolderExists(parentPath) Then Exit Function
   End If
   Err.Clear
   fso.CreateFolder folderPath
   AlvEnsureFolderExists = (Err.Number = 0 Or fso.FolderExists(folderPath))
   Err.Clear
End Function

Function AlvDeleteFileIfExists(filePath)
   Dim fso
   On Error Resume Next
   AlvDeleteFileIfExists = True
   Set fso = CreateObject("Scripting.FileSystemObject")
   If fso.FileExists(CStr(filePath)) Then
      Err.Clear
      fso.DeleteFile CStr(filePath), True
      AlvDeleteFileIfExists = (Err.Number = 0)
      Err.Clear
   End If
End Function

Function AlvWaitReady(sapSession, timeoutMs)
   Dim waited
   On Error Resume Next
   waited = 0
   Do While waited <= CLng(timeoutMs)
      Err.Clear
      If Not CBool(sapSession.Busy) Then
         AlvWaitReady = True
         Err.Clear
         Exit Function
      End If
      Err.Clear
      WScript.Sleep 250
      waited = waited + 250
   Loop
   AlvWaitReady = False
End Function

Function AlvWaitForObject(sapSession, id, timeoutMs)
   Dim waited
   On Error Resume Next
   waited = 0
   Do While waited <= CLng(timeoutMs)
      If AlvObjectExists(sapSession, id) Then
         AlvWaitForObject = True
         Exit Function
      End If
      WScript.Sleep 250
      waited = waited + 250
   Loop
   AlvWaitForObject = False
End Function

Function AlvIsExportDialog(sapSession)
   ' A generic wnd[1] can be a stale SAP popup. Only accept known export UI.
   On Error Resume Next
   AlvIsExportDialog = False
   If Not AlvObjectExists(sapSession, "wnd[1]") Then Exit Function
   If AlvObjectExists(sapSession, "wnd[1]/usr/ctxtDY_PATH") Then
      AlvIsExportDialog = True
      Exit Function
   End If
   AlvIsExportDialog = AlvObjectExists(sapSession, "wnd[1]/tbar[0]/btn[0]")
End Function

Function AlvPopupTitle(sapSession)
   On Error Resume Next
   AlvPopupTitle = ""
   If Not AlvObjectExists(sapSession, "wnd[1]") Then Exit Function
   Err.Clear
   AlvPopupTitle = CStr(sapSession.findById("wnd[1]").Text)
   Err.Clear
End Function

Function AlvDismissUnexpectedDialog(sapSession, ByRef detail)
   Dim waited
   On Error Resume Next
   AlvDismissUnexpectedDialog = False
   detail = ""
   If Not AlvObjectExists(sapSession, "wnd[1]") Then
      AlvDismissUnexpectedDialog = True
      Exit Function
   End If
   If AlvIsExportDialog(sapSession) Then
      AlvDismissUnexpectedDialog = True
      Exit Function
   End If

   detail = "unexpected SAP popup before export, title=" & AlvPopupTitle(sapSession)
   Err.Clear
   sapSession.findById("wnd[1]").sendVKey 12
   If Err.Number <> 0 Then
      detail = detail & "; cancel failed - " & Err.Description
      Err.Clear
      Exit Function
   End If

   waited = 0
   Do While waited <= 3000
      If Not AlvObjectExists(sapSession, "wnd[1]") Then
         WScript.Echo "INFO: dismissed " & detail
         AlvDismissUnexpectedDialog = True
         Exit Function
      End If
      WScript.Sleep 200
      waited = waited + 200
   Loop
   detail = detail & "; cancel did not close the popup"
End Function

Function AlvWaitForExportDialog(sapSession, timeoutMs, ByRef detail)
   Dim waited
   On Error Resume Next
   AlvWaitForExportDialog = False
   detail = ""
   waited = 0
   Do While waited <= CLng(timeoutMs)
      If AlvIsExportDialog(sapSession) Then
         AlvWaitForExportDialog = True
         Exit Function
      End If
      If AlvObjectExists(sapSession, "wnd[1]") Then
         detail = "unexpected SAP popup instead of ALV export dialog, title=" & AlvPopupTitle(sapSession)
         Exit Function
      End If
      WScript.Sleep 250
      waited = waited + 250
   Loop
   detail = "ALV export dialog did not open"
End Function

Function AlvFileReady(filePath)
   Dim fso, fileObj, size1, size2
   On Error Resume Next
   AlvFileReady = False
   Set fso = CreateObject("Scripting.FileSystemObject")
   If Not fso.FileExists(CStr(filePath)) Then Exit Function
   Set fileObj = fso.GetFile(CStr(filePath))
   size1 = CLng(fileObj.Size)
   If size1 <= 0 Then Exit Function
   WScript.Sleep 500
   Set fileObj = fso.GetFile(CStr(filePath))
   size2 = CLng(fileObj.Size)
   AlvFileReady = (size1 = size2 And size2 > 0)
   Err.Clear
End Function

Function AlvWaitForFileReady(filePath, timeoutMs)
   Dim waited, stableChecks, previousSize, currentSize, fso
   On Error Resume Next
   AlvWaitForFileReady = False
   waited = 0
   stableChecks = 0
   previousSize = -1
   Set fso = CreateObject("Scripting.FileSystemObject")
   Do While waited <= CLng(timeoutMs)
      Err.Clear
      If fso.FileExists(CStr(filePath)) Then
         currentSize = CLng(fso.GetFile(CStr(filePath)).Size)
         If Err.Number = 0 And currentSize > 0 And currentSize = previousSize Then
            stableChecks = stableChecks + 1
            If stableChecks >= 4 Then
               AlvWaitForFileReady = True
               Exit Function
            End If
         Else
            stableChecks = 0
         End If
         If Err.Number = 0 Then previousSize = currentSize
      Else
         stableChecks = 0
         previousSize = -1
      End If
      Err.Clear
      WScript.Sleep 500
      waited = waited + 500
   Loop
   AlvWaitForFileReady = False
End Function

Sub AlvConfirmOverwriteIfPresent(sapSession)
   Dim confirmTry, obj
   On Error Resume Next
   For confirmTry = 1 To 5
      WScript.Sleep 300
      If Not AlvObjectExists(sapSession, "wnd[1]") Then Exit For
      Err.Clear
      Set obj = sapSession.findById("wnd[1]/usr/btnSPOP-OPTION1")
      If Err.Number = 0 And IsObject(obj) Then
         obj.press
         WScript.Echo "INFO: confirmed ALV export overwrite via OPTION1"
      Else
         Err.Clear
         Set obj = sapSession.findById("wnd[1]/tbar[0]/btn[0]")
         If Err.Number = 0 And IsObject(obj) And Not AlvObjectExists(sapSession, "wnd[1]/usr/ctxtDY_PATH") Then
            obj.press
            WScript.Echo "INFO: confirmed ALV export dialog via toolbar OK"
         End If
      End If
      Err.Clear
   Next
End Sub

Function AlvTryRecordedContextExport(sapSession, grid, dialogTimeoutMs, ByRef detail)
   ' Generalized from Script1.vbs. The recorder-specific btn[8], row 8 and
   ' SMAKTX column are intentionally excluded because they are not portable
   ' across reports; contextMenu + &XXL is the shared ALV export behavior.
   On Error Resume Next
   AlvTryRecordedContextExport = False
   detail = ""

   Err.Clear
   grid.contextMenu
   If Err.Number <> 0 Then
      detail = "fallback ALV grid contextMenu is not ready - " & Err.Description
      Err.Clear
      Exit Function
   End If

   WScript.Sleep 250
   Err.Clear
   grid.selectContextMenuItem "&XXL"
   If Err.Number <> 0 Then
      detail = "fallback ALV grid contextMenu &XXL failed - " & Err.Description
      Err.Clear
      Exit Function
   End If

   If Not AlvWaitForExportDialog(sapSession, dialogTimeoutMs, detail) Then
      detail = "fallback ALV grid contextMenu export failed - " & detail
      Exit Function
   End If

   WScript.Echo "INFO: pressed fallback ALV grid contextMenu export &XXL from Script1"
   AlvTryRecordedContextExport = True
End Function

Function AlvElapsedMilliseconds(startedSeconds)
   Dim currentSeconds
   currentSeconds = Timer
   If currentSeconds < startedSeconds Then currentSeconds = currentSeconds + 86400
   AlvElapsedMilliseconds = CLng((currentSeconds - startedSeconds) * 1000)
End Function

Sub AlvCaptureRecoverySessions()
   Dim gui, app, conn, candidate, i, j, hwnd, sid, client, user
   On Error Resume Next
   WScript.Echo "ALV_RECOVERY_SNAPSHOT_BEGIN"
   Err.Clear
   Set gui = GetObject("SAPGUI")
   Set app = gui.GetScriptingEngine
   If Err.Number <> 0 Then Exit Sub
   For i = 0 To app.Children.Count - 1
      Err.Clear
      Set conn = app.Children.Item(CInt(i))
      If Err.Number <> 0 Then Exit Sub
      For j = 0 To conn.Children.Count - 1
         Err.Clear
         Set candidate = conn.Children.Item(CInt(j))
         hwnd = CStr(candidate.findById("wnd[0]").Handle)
         sid = CStr(candidate.Info.SystemName)
         client = CStr(candidate.Info.Client)
         user = CStr(candidate.Info.User)
         If Err.Number <> 0 Then Exit Sub
         WScript.Echo "ALV_RECOVERY_SESSION=" & hwnd & "|" & sid & "|" & client & "|" & user
      Next
   Next
   If Err.Number = 0 Then WScript.Echo "ALV_RECOVERY_SNAPSHOT_END"
   Err.Clear
End Sub

Function AlvPressExportEntry(sapSession, timeoutMs)
   Dim grid, waited, lastError, startedAt, popupDetail
   On Error Resume Next
   AlvPressExportEntry = False
   WScript.Echo "ALV_EXPORT_BEGIN"
   AlvCaptureRecoverySessions
   waited = 0
   lastError = ""
   startedAt = Timer

   ' ALV toolbars and context menus can appear after the grid itself is ready.
   ' Retry until the configured export timeout instead of treating the first
   ' unavailable toolbar state as a report failure.
   Do While AlvElapsedMilliseconds(startedAt) <= CLng(timeoutMs)
      If AlvObjectExists(sapSession, "wnd[1]") Then
         If AlvIsExportDialog(sapSession) Then
            WScript.Echo "INFO: ALV export dialog is already open"
            AlvPressExportEntry = True
            Exit Function
         End If
         popupDetail = ""
         If Not AlvDismissUnexpectedDialog(sapSession, popupDetail) Then
            lastError = popupDetail
            WScript.Echo "WARN: cannot clear unexpected SAP popup before ALV export - " & lastError
            Exit Function
         End If
      End If

      ' selectAll can leave the ALV control temporarily busy even though the
      ' preceding report execution already returned. Do not reacquire controls
      ' until the SAP GUI scripting session reports idle.
      If Not AlvWaitReady(sapSession, 30000) Then
         lastError = "SAP GUI session did not become idle before ALV export"
         WScript.Echo "WARN: " & lastError
         Exit Function
      End If
      WScript.Sleep 300

      Err.Clear
      Set grid = sapSession.findById("wnd[0]/usr/cntlGRID1/shellcont/shell")
      If Err.Number = 0 And IsObject(grid) Then
         grid.pressToolbarContextButton "&MB_EXPORT"
         If Err.Number = 0 Then
            WScript.Sleep 250
            Err.Clear
            grid.selectContextMenuItem "&XXL"
            If Err.Number = 0 Then
               If AlvWaitForExportDialog(sapSession, 3000, popupDetail) Then
                  WScript.Echo "INFO: pressed ALV grid context export &XXL"
                  AlvPressExportEntry = True
                  Exit Function
               End If
               lastError = "ALV grid context export did not open an export dialog - " & popupDetail
            Else
               lastError = "ALV grid context menu &XXL failed - " & Err.Description
            End If
         Else
            lastError = "ALV grid export context button is not ready - " & Err.Description
         End If

         Err.Clear
         grid.pressToolbarButton "&XXL"
         If Err.Number = 0 Then
            If AlvWaitForExportDialog(sapSession, 3000, popupDetail) Then
               WScript.Echo "INFO: pressed ALV grid toolbar &XXL"
               AlvPressExportEntry = True
               Exit Function
            End If
            lastError = "ALV grid toolbar &XXL did not open an export dialog - " & popupDetail
         Else
            lastError = "ALV grid toolbar &XXL is not ready - " & Err.Description
         End If

         ' Script1.vbs fallback is only used after normal toolbar paths fail.
         If AlvTryRecordedContextExport(sapSession, grid, 3000, lastError) Then
            AlvPressExportEntry = True
            Exit Function
         End If
      Else
         lastError = "ALV grid control is not ready - " & Err.Description
      End If

      ' The recorder-confirmed grid paths run before a guessed global toolbar
      ' button. Some reports do not expose btn[43] and SAP can reject probes
      ' while the ALV control is becoming available.
      If Not AlvObjectExists(sapSession, "wnd[1]") Then
         Err.Clear
         If AlvObjectExists(sapSession, "wnd[0]/tbar[1]/btn[43]") Then
            sapSession.findById("wnd[0]/tbar[1]/btn[43]").press
            If Err.Number = 0 Then
               If AlvWaitForExportDialog(sapSession, 3000, popupDetail) Then
                  WScript.Echo "INFO: pressed ALV export button 43"
                  AlvPressExportEntry = True
                  Exit Function
               End If
               lastError = "toolbar button 43 did not open an export dialog - " & popupDetail
            Else
               lastError = "toolbar button 43 press failed - " & Err.Description
            End If
         End If
      End If

      waited = AlvElapsedMilliseconds(startedAt)
      If waited > 0 And (waited Mod 5000) < 500 Then
         WScript.Echo "INFO: waiting for ALV export entry, waitedMs=" & CStr(waited) & ", last=" & lastError
      End If
      Err.Clear
      WScript.Sleep 500
   Loop

   waited = AlvElapsedMilliseconds(startedAt)
   AlvLogToolbarButtons sapSession
   WScript.Echo "WARN: ALV export entry did not become ready, waitedMs=" & CStr(waited) & ", last=" & lastError
   Err.Clear
End Function

Sub AlvLogToolbarButtons(sapSession)
   Dim buttonIndex, button, tooltipText, textValue
   On Error Resume Next
   For buttonIndex = 0 To 80
      Err.Clear
      Set button = sapSession.findById("wnd[0]/tbar[1]/btn[" & CStr(buttonIndex) & "]")
      If Err.Number = 0 And IsObject(button) Then
         tooltipText = ""
         textValue = ""
         Err.Clear
         tooltipText = CStr(button.Tooltip)
         Err.Clear
         textValue = CStr(button.Text)
         Err.Clear
         WScript.Echo "INFO: ALV toolbar button id=btn[" & CStr(buttonIndex) & "], tooltip=" & tooltipText & ", text=" & textValue
      End If
      Err.Clear
   Next
End Sub

Function AlvExportedWorkbookIsOpen(filePath)
   Dim targetPath, excelApp, workbookIndex, workbook, workbookPath
   Dim wmi, procs, proc, cmd
   On Error Resume Next
   AlvExportedWorkbookIsOpen = False
   targetPath = LCase(Replace(CStr(filePath), "/", "\"))

   Err.Clear
   Set excelApp = GetObject(, "Excel.Application")
   If Err.Number = 0 And IsObject(excelApp) Then
      For workbookIndex = excelApp.Workbooks.Count To 1 Step -1
         Err.Clear
         Set workbook = excelApp.Workbooks.Item(CInt(workbookIndex))
         workbookPath = ""
         If Err.Number = 0 And IsObject(workbook) Then workbookPath = LCase(Replace(CStr(workbook.FullName), "/", "\"))
         If Err.Number = 0 And workbookPath = targetPath Then
            AlvExportedWorkbookIsOpen = True
            Err.Clear
            Exit Function
         End If
         Err.Clear
      Next
   End If

   Err.Clear
   Set wmi = GetObject("winmgmts:\\.\root\cimv2")
   If Err.Number = 0 And IsObject(wmi) Then
      Set procs = wmi.ExecQuery("SELECT ProcessId, CommandLine FROM Win32_Process WHERE Name='EXCEL.EXE'")
      If Err.Number = 0 Then
         For Each proc In procs
            cmd = ""
            If Not IsNull(proc.CommandLine) Then cmd = LCase(Replace(CStr(proc.CommandLine), "/", "\"))
            If InStr(cmd, targetPath) > 0 Then
               AlvExportedWorkbookIsOpen = True
               Err.Clear
               Exit Function
            End If
            Err.Clear
         Next
      End If
   End If
   Err.Clear
End Function

Function AlvForceCloseExportedExcelProcess(filePath)
   Dim fso, network, wmi, scripts, script, candidates, candidate, currentSession, scriptCount
   Dim targetPath, approvedRoot, commandLine, ownerUser, ownerDomain, ownerResult, code, pending, retry
   On Error Resume Next
   Err.Clear
   AlvForceCloseExportedExcelProcess = False
   Set fso = CreateObject("Scripting.FileSystemObject")
   targetPath = LCase(fso.GetAbsolutePathName(CStr(filePath)))
   approvedRoot = "d:\rpa\" & ChrW(&H4E34) & ChrW(&H65F6) & ChrW(&H6587) & ChrW(&H4EF6) & "\alv" & ChrW(&H672C) & ChrW(&H5730) & ChrW(&H6682) & ChrW(&H5B58) & "\"
   If Err.Number <> 0 Then Exit Function
   If Left(targetPath, Len(approvedRoot)) <> approvedRoot Or LCase(fso.GetExtensionName(targetPath)) <> "xlsx" Then Exit Function
   Set network = CreateObject("WScript.Network")
   Set wmi = GetObject("winmgmts:\\.\root\cimv2")
   If Err.Number <> 0 Then Exit Function
   currentSession = -1
   scriptCount = 0
   Set scripts = wmi.ExecQuery("SELECT ProcessId, SessionId, CommandLine FROM Win32_Process WHERE Name='cscript.exe' OR Name='wscript.exe'")
   For Each script In scripts
      If Not IsNull(script.CommandLine) Then
         If InStr(LCase(CStr(script.CommandLine)), LCase(WScript.ScriptFullName)) > 0 Then
            currentSession = CLng(script.SessionId)
            scriptCount = scriptCount + 1
         End If
      End If
   Next
   If Err.Number <> 0 Or scriptCount <> 1 Or currentSession < 0 Then Exit Function
   For retry = 0 To 20
      pending = 0
      Err.Clear
      Set candidates = wmi.ExecQuery("SELECT * FROM Win32_Process WHERE Name='EXCEL.EXE'")
      If Err.Number <> 0 Then Exit Function
      For Each candidate In candidates
         commandLine = ""
         If Not IsNull(candidate.CommandLine) Then commandLine = LCase(Replace(CStr(candidate.CommandLine), "/", "\"))
         If CLng(candidate.SessionId) = currentSession Then
            ownerUser = ""
            ownerDomain = ""
            Err.Clear
            ownerResult = candidate.GetOwner(ownerUser, ownerDomain)
            If Err.Number <> 0 Or ownerResult <> 0 Then Exit Function
            If LCase(ownerUser) = LCase(network.UserName) And LCase(ownerDomain) = LCase(network.UserDomain) Then
            pending = pending + 1
            If retry = 0 Then
               code = candidate.Terminate()
               If Err.Number <> 0 Or code <> 0 Then Exit Function
               WScript.Echo "WARN: force closed dedicated-account Excel process pid=" & CStr(candidate.ProcessId) & "; triggerFile=" & CStr(filePath)
            End If
            End If
         End If
      Next
      If Err.Number <> 0 Then Exit Function
      If pending = 0 Then
         AlvForceCloseExportedExcelProcess = True
         Exit Function
      End If
      WScript.Sleep 250
   Next
End Function

Function AlvCloseExportedExcelWorkbook(filePath)
   Dim targetPath, waited, excelApp, workbookIndex, workbook, workbookPath
   Dim closedCount, lastCloseError, workbookCount
   On Error Resume Next
   AlvCloseExportedExcelWorkbook = False
   targetPath = LCase(Replace(CStr(filePath), "/", "\"))
   waited = 0
   lastCloseError = "Excel workbook was not attached"

   Do While waited <= 30000
      closedCount = 0
      Err.Clear
      Set excelApp = GetObject(, "Excel.Application")
      If Err.Number <> 0 Then lastCloseError = "Excel attach error=" & CStr(Err.Number) & ": " & Err.Description
      If Err.Number = 0 And IsObject(excelApp) Then
         Err.Clear
         workbookCount = excelApp.Workbooks.Count
         If Err.Number = 0 Then
            lastCloseError = "target not found in attached Excel instance; workbookCount=" & CStr(workbookCount)
         Else
            lastCloseError = "Excel workbooks error=" & CStr(Err.Number) & ": " & Err.Description
         End If
         Err.Clear
         excelApp.DisplayAlerts = False
         For workbookIndex = excelApp.Workbooks.Count To 1 Step -1
            Err.Clear
            Set workbook = excelApp.Workbooks.Item(CInt(workbookIndex))
            workbookPath = ""
            If Err.Number = 0 And IsObject(workbook) Then workbookPath = LCase(Replace(CStr(workbook.FullName), "/", "\"))
            If Err.Number = 0 And workbookPath = targetPath Then
               workbook.Close False
               If Err.Number <> 0 Then lastCloseError = "Excel close error=" & CStr(Err.Number) & ": " & Err.Description
               If Err.Number = 0 Then
                  closedCount = closedCount + 1
                  WScript.Echo "INFO: closed exported Excel workbook=" & CStr(filePath)
               End If
            End If
            Err.Clear
         Next
         If closedCount > 0 Then
            WScript.Sleep 500
            If excelApp.Workbooks.Count = 0 Then excelApp.Quit
            AlvCloseExportedExcelWorkbook = True
            Err.Clear
            Exit Function
         End If
      End If

      WScript.Sleep 500
      If Not AlvExportedWorkbookIsOpen(filePath) Then
         WScript.Echo "INFO: exported Excel workbook closed or was not open=" & CStr(filePath)
         AlvCloseExportedExcelWorkbook = True
         Err.Clear
         Exit Function
      End If

      WScript.Sleep 500
      waited = waited + 1000
   Loop

   If Not AlvExportedWorkbookIsOpen(filePath) Then
      WScript.Echo "INFO: exported Excel workbook closed after final check=" & CStr(filePath)
      AlvCloseExportedExcelWorkbook = True
   Else
      WScript.Echo "WARN: exported Excel workbook remains open after graceful close timeout=" & CStr(filePath) & "; diagnostic=" & lastCloseError
      AlvCloseExportedExcelWorkbook = AlvForceCloseExportedExcelProcess(filePath)
   End If
   Err.Clear
End Function

Function AlvBuildExportFilename(baseFileName, suffix)
   Dim fso, stem, ext
   On Error Resume Next
   suffix = Trim(CStr(suffix))
   AlvBuildExportFilename = CStr(baseFileName)
   If suffix = "" Then Exit Function
   Set fso = CreateObject("Scripting.FileSystemObject")
   stem = fso.GetBaseName(CStr(baseFileName))
   ext = fso.GetExtensionName(CStr(baseFileName))
   If Trim(CStr(stem)) = "" Then stem = "sap_alv"
   suffix = Replace(Replace(Replace(suffix, " ", "_"), "\", "_"), "/", "_")
   If Trim(CStr(ext)) = "" Then
      AlvBuildExportFilename = stem & "_" & suffix & ".xlsx"
   Else
      AlvBuildExportFilename = stem & "_" & suffix & "." & ext
   End If
   Err.Clear
End Function

Function AlvExportIfConfigured(sapSession, exportDir, exportFilename, timeoutMs)
   Dim outputFile
   On Error Resume Next
   AlvExportIfConfigured = False
   exportDir = Trim(CStr(exportDir))
   exportFilename = Trim(CStr(exportFilename))
   WScript.Echo "INFO: ALV export target dir=" & exportDir & ", filename=" & exportFilename
   If exportDir = "" Or exportFilename = "" Then AlvFail "ALV export target is empty", 8
   If Not AlvEnsureFolderExists(exportDir) Then AlvFail "ALV export folder could not be prepared: " & exportDir, 8

   outputFile = AlvCombinePath(exportDir, exportFilename)
   If Not AlvDeleteFileIfExists(outputFile) Then AlvFail "ALV export target could not be cleared before export: " & outputFile, 8
   If Not AlvPressExportEntry(sapSession, timeoutMs) Then AlvFail "ALV export entry not found or not usable before timeout", 8

   If Not AlvWaitForObject(sapSession, "wnd[1]", 10000) Then AlvFail "ALV export dialog did not open", 8
   If Not AlvObjectExists(sapSession, "wnd[1]/usr/ctxtDY_PATH") Then
      Err.Clear
      sapSession.findById("wnd[1]/tbar[0]/btn[0]").press
      If Err.Number <> 0 Then AlvFail "confirm ALV export format dialog failed - " & Err.Description, 8
      WScript.Echo "INFO: confirmed ALV export format dialog"
   End If

   If Not AlvWaitForObject(sapSession, "wnd[1]/usr/ctxtDY_PATH", 10000) Then AlvFail "ALV export path field did not appear", 8
   Err.Clear
   sapSession.findById("wnd[1]/usr/ctxtDY_PATH").Text = exportDir
   sapSession.findById("wnd[1]/usr/ctxtDY_FILENAME").Text = exportFilename
   sapSession.findById("wnd[1]/usr/ctxtDY_FILENAME").caretPosition = Len(exportFilename)
   sapSession.findById("wnd[1]/tbar[0]/btn[0]").press
   If Err.Number <> 0 Then AlvFail "submit ALV export file path failed - " & Err.Description, 8
   WScript.Echo "INFO: submitted ALV export file=" & outputFile

   AlvConfirmOverwriteIfPresent sapSession
   If Not AlvWaitForFileReady(outputFile, timeoutMs) Then AlvFail "ALV export file was not created before timeout: " & outputFile, 8
   WScript.Echo "INFO: ALV export file ready=" & outputFile
   If Not AlvCloseExportedExcelWorkbook(outputFile) Then AlvFail "ALV export workbook could not be closed safely: " & outputFile, 8
   WScript.Echo "OUTPUT_FILE=" & outputFile
   AlvExportIfConfigured = True
End Function
