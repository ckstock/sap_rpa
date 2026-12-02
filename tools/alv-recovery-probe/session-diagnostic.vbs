On Error Resume Next
Dim gui, app, conn, session, i, j, k, wnd, command, option1
Set gui = GetObject("SAPGUI")
If Err.Number <> 0 Then WScript.Echo "NO_SAPGUI": WScript.Quit 1
Set app = gui.GetScriptingEngine
For i = 0 To app.Children.Count - 1
   Set conn = app.Children.Item(CInt(i))
   WScript.Echo "CONNECTION=" & conn.Id & ";description=" & conn.Description
   For j = 0 To conn.Children.Count - 1
      Set session = conn.Children.Item(CInt(j))
      WScript.Echo "SESSION=" & session.Id & ";system=" & session.Info.SystemName & ";client=" & session.Info.Client & ";user=" & session.Info.User & ";transaction=" & session.Info.Transaction
      WScript.Echo "SESSION_BUSY=" & session.Busy
      For k = 0 To 3
         Err.Clear
         Set wnd = Nothing
         Set wnd = session.findById("wnd[" & k & "]")
         WScript.Echo "WINDOW_" & k & "_ERR=" & Err.Number
         Err.Clear
         If Not wnd Is Nothing Then
            WScript.Echo "WINDOW=" & wnd.Id & ";type=" & wnd.Type & ";title=" & wnd.Text & ";handle=" & wnd.Handle
            Dump wnd, 0
         End If
      Next
      Err.Clear
      Set command = session.findById("wnd[0]/tbar[0]/okcd")
      WScript.Echo "COMMAND_ERR=" & Err.Number
   Next
Next
Sub Dump(node, depth)
   Dim child, n, txt
   On Error Resume Next
   If depth > 3 Then Exit Sub
   For n = 0 To node.Children.Count - 1
      Err.Clear
      Set child = node.Children.Item(CInt(n))
      If Err.Number = 0 Then
         txt = ""
         If child.Type <> "GuiPasswordField" Then txt = child.Text
         WScript.Echo "CONTROL=" & child.Id & ";type=" & child.Type & ";text=" & txt
         Dump child, depth + 1
      End If
   Next
End Sub
