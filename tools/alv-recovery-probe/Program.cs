using System.Diagnostics;
using System.Reflection;
using System.Text;
using System.Text.Json;

// Explicit maintenance-window probe. Never calls the report's SAP save button or network archive.
if (args.Length != 3 || (args[0] != "--maintenance-window" && args[0] != "--cleanup-visible-sessions"))
{
    Console.Error.WriteLine("Usage: AlvRecoveryProbe --maintenance-window <runtime-root> <plant>. Queue must be idle.");
    return 2;
}
try
{
bool cleanupOnly = args[0] == "--cleanup-visible-sessions";
using (var identity = System.Security.Principal.WindowsIdentity.GetCurrent())
{
    bool elevated = new System.Security.Principal.WindowsPrincipal(identity)
        .IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
    Console.WriteLine($"PROBE_DESKTOP_CONTEXT session={Process.GetCurrentProcess().SessionId}; elevated={elevated}");
    if (elevated && !cleanupOnly) throw new InvalidOperationException("Run the SAP probe with the same limited interactive token as the formal API, not an administrator token.");
    if (!elevated && cleanupOnly) throw new InvalidOperationException("Maintenance session cleanup requires the administrator token.");
}
string root = Path.GetFullPath(args[1]);
string plant = args[2];
if (!System.Text.RegularExpressions.Regex.IsMatch(plant, "^[A-Z0-9]{4}$")) return 2;
using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(8) };
async Task CheckIdle()
{
    using var json = JsonDocument.Parse(await http.GetStringAsync("http://127.0.0.1:8080/api/queue/status"));
    var value = json.RootElement;
    if (value.GetProperty("mode").GetString() != "disabled")
        throw new InvalidOperationException("Maintenance requires SAP_RPA_DISABLE_QUEUE=1; no live queue may run during the probe.");
    if (value.GetProperty("queuedCount").GetInt32() != 0 || !string.IsNullOrEmpty(value.GetProperty("runningRunId").GetString()))
        throw new InvalidOperationException("Queue is not idle; maintenance probe aborted.");
}
await CheckIdle();
Environment.SetEnvironmentVariable("SAP_RPA_HOME", root);
var assembly = Assembly.Load("SapWebLauncher");
Type program = assembly.GetType("SapWebLauncher.Program", true)!;
Type parameters = assembly.GetType("SapWebLauncher.SapRunParams", true)!;
object p = Activator.CreateInstance(parameters)!;
void Set(string key, string value) => parameters.GetProperty(key)!.SetValue(p, value);
object? Call(string name, params object?[] inputs) => program.GetMethods(BindingFlags.Static | BindingFlags.NonPublic)
    .Single(method => method.Name == name && method.GetParameters().Length == inputs.Length).Invoke(null, inputs);
void Success(object? result)
{
    string? status = result?.GetType().GetProperty("Status")?.GetValue(result) as string;
    if (status != "success") throw new InvalidOperationException("SAP login probe failed; consult launcher log (credentials not printed).");
}
Set("TCode", "ZFI072A");
Set("Script", "ZFI072A.vbs");
Set("Plants", plant);
Set("Plant", plant);
Set("ParentRunId", "READONLY-ALV-RECOVERY-PROBE");
Call("ApplyLocalConfig", p);
string scripts = Path.Combine(root, "RpaProject", "网页启动登录", "transactions");
if (cleanupOnly)
{
    string cleanupTrigger = Path.Combine(root, "临时文件", "ALV本地暂存", "maintenance-preflight.xlsx");
    if (!(bool)Call("TerminateExcelProcessForAlvExport", cleanupTrigger)!)
        throw new InvalidOperationException("Dedicated-account Excel cleanup did not confirm remaining=0.");
    Console.WriteLine("MAINTENANCE_DEDICATED_EXCEL_CLEANUP_PASS remaining=0");
    // Inspect identities with the old session's elevation, but never login or export at that elevation.
    string helper = File.ReadAllText(Path.Combine(scripts, "sap_alv_export_helper.vbs"));
    string capture = System.Text.RegularExpressions.Regex.Match(helper,
        @"Sub AlvCaptureRecoverySessions\(\)[\s\S]*?End Sub").Value;
    if (string.IsNullOrWhiteSpace(capture)) throw new InvalidDataException("Missing session identity capture function.");
    string snapshotScript = Path.Combine(Path.GetTempPath(), $"sap_rpa_probe_cleanup_{Guid.NewGuid():N}.vbs");
    try
    {
        File.WriteAllText(snapshotScript, capture + "\r\nAlvCaptureRecoverySessions\r\n", Encoding.Unicode);
        var psi = new ProcessStartInfo((string)Call("ResolveCscriptPath")!)
        { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
        psi.ArgumentList.Add("//T:20"); psi.ArgumentList.Add("//nologo"); psi.ArgumentList.Add(snapshotScript);
        using var child = Process.Start(psi)!;
        var outputTask = child.StandardOutput.ReadToEndAsync();
        var errorTask = child.StandardError.ReadToEndAsync();
        try { await child.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(25)); }
        catch { if (!child.HasExited) child.Kill(true); throw; }
        string snapshot = await outputTask.WaitAsync(TimeSpan.FromSeconds(5));
        string error = await errorTask.WaitAsync(TimeSpan.FromSeconds(5));
        if (child.ExitCode != 0) throw new InvalidOperationException($"Session snapshot failed: exit={child.ExitCode}; {error}");
        var lines = snapshot.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
        foreach (string line in lines) Console.WriteLine(line);
        if (!lines.Any(line => line.StartsWith("ALV_RECOVERY_SESSION=")))
        {
            Console.WriteLine("MAINTENANCE_SESSION_CLEANUP_NO_VISIBLE_SESSIONS (no process terminated)");
            return 0;
        }
        if (!lines.Contains("ALV_RECOVERY_SNAPSHOT_END")) throw new InvalidDataException("Incomplete session identity snapshot; refusing cleanup.");
        var type = assembly.GetType("SapWebLauncher.SapGuiRecoveryTargets", true)!;
        object snapshotTargets = Activator.CreateInstance(type)!;
        foreach (string line in lines) type.GetMethod("Observe")!.Invoke(snapshotTargets, new object[] { line });
        await CheckIdle();
        bool cleaned = (bool)type.GetMethod("TerminateTargets")!.Invoke(snapshotTargets, new object[] {
            (string)Call("BuildSapTargetSystemMatcher", p)!,
            (string)parameters.GetProperty("Client")!.GetValue(p)!,
            (string)parameters.GetProperty("User")!.GetValue(p)!,
            (Action<string>)Console.WriteLine })!;
        if (!cleaned) throw new InvalidOperationException("Session cleanup could not safely identify and stop target robot processes. No reports executed.");
        Console.WriteLine("MAINTENANCE_TARGET_SESSION_CLEANUP_PASS (no login, no report, no Excel operation)");
        return 0;
    }
    finally { File.Delete(snapshotScript); }
}
Success(Call("LaunchSapGuiAndExecute", p, true));
Console.WriteLine("SAP_LOGIN_READY");

string template = File.ReadAllText(Path.Combine(scripts, "ZFI072A.vbs"));
string saveMarker = "   WScript.Echo \"INFO: ALV export completed; press SAP save for ZFI072A report output\"";
if (template.Split(saveMarker).Length != 2) throw new InvalidDataException("SAP save boundary not unique; refusing probe.");
template = template.Replace(saveMarker,
    "   WScript.Echo \"READONLY_PROBE_EXPORT_COMPLETE\"\r\n   WScript.Quit 0\r\n" + saveMarker);
string output = Path.Combine(root, "临时文件", "ALV本地暂存", "recovery-verification", DateTime.Now.ToString("yyyyMMdd-HHmmss"));
Directory.CreateDirectory(output);
var targetType = assembly.GetType("SapWebLauncher.SapGuiRecoveryTargets", true)!;
object targets = Activator.CreateInstance(targetType)!;
MethodInfo observe = targetType.GetMethod("Observe")!;
object? Props(string key) => parameters.GetProperty(key)!.GetValue(p);
string exportedFile = "";
async Task Export(int index)
{
    await CheckIdle();
    var now = DateTime.Today;
    int offset = ((int)now.DayOfWeek + 6) % 7;
    DateTime monday = now.AddDays(-offset);
    string filename = $"readonly-{plant}-{index}.xlsx";
    string code = template;
    object sessionProbe = Call("ProbeSapSession", p, true)!;
    string details = (string)sessionProbe.GetType().GetProperty("Details")!.GetValue(sessionProbe)!;
    string sid = System.Text.RegularExpressions.Regex.Match(details, @"OK:\s*system=([^,;]+)").Groups[1].Value;
    if (string.IsNullOrWhiteSpace(sid)) throw new InvalidOperationException("Target SAP SID could not be confirmed.");
    var values = new Dictionary<string, string>
    {
        // The recorded card script accepts one real SID, not the launcher's alias list.
        ["SAP_SYSTEM"] = sid,
        ["SAP_CLIENT"] = (string)Props("Client")!, ["SAP_USER"] = (string)Props("User")!,
        ["PLANTS"] = plant, ["PARENT_RUN_ID"] = "READONLY-ALV-RECOVERY-PROBE",
        ["YEAR"] = System.Globalization.ISOWeek.GetYear(monday).ToString(),
        ["WEEK"] = System.Globalization.ISOWeek.GetWeekOfYear(monday).ToString(),
        ["PERIOD"] = monday.ToString("yyyy.MM.dd"), ["WEEK_END"] = monday.AddDays(6).ToString("yyyy.MM.dd"),
        ["ALV_EXPORT_DIR"] = output, ["ALV_EXPORT_FILENAME"] = filename, ["SCRIPT_DIR"] = scripts,
        ["FACTORY_GROUP"] = ""
    };
    foreach (var value in values) code = code.Replace("{" + value.Key + "}", value.Value.Replace("\"", "\"\""));
    string script = Path.Combine(output, $"probe-{index}.vbs");
    File.WriteAllText(script, code, Encoding.Unicode);
    var psi = new ProcessStartInfo((string)Call("ResolveCscriptPath")!)
    {
        UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true
    };
    psi.ArgumentList.Add("//T:660"); psi.ArgumentList.Add("//nologo"); psi.ArgumentList.Add(script);
    using var child = Process.Start(psi)!;
    var lines = new List<string>();
    child.OutputDataReceived += (_, line) =>
    {
        if (line.Data == null) return;
        lock (lines) { lines.Add(line.Data); observe.Invoke(targets, new object[] { line.Data }); }
        Console.WriteLine($"EXPORT_{index}: {line.Data}");
    };
    child.BeginOutputReadLine();
    var error = child.StandardError.ReadToEndAsync();
    try { await child.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(670)); }
    catch { if (!child.HasExited) child.Kill(true); throw; }
    string stderr = await error;
    if (child.ExitCode != 0 || !lines.Contains("READONLY_PROBE_EXPORT_COMPLETE"))
        throw new InvalidOperationException($"Read-only SAP export failed: exit={child.ExitCode}; {stderr}");
    exportedFile = Path.Combine(output, filename);
    object result = Activator.CreateInstance(assembly.GetType("SapWebLauncher.RunResultRequest", true)!)!;
    var files = (System.Collections.IList)result.GetType().GetProperty("Files")!.GetValue(result)!;
    object file = Activator.CreateInstance(assembly.GetType("SapWebLauncher.RunFile", true)!)!;
    file.GetType().GetProperty("Path")!.SetValue(file, exportedFile); files.Add(file);
    Call("ValidateReportedAlvFiles", result);
    Console.WriteLine($"READONLY_EXPORT_VALIDATED index={index}; file={exportedFile}; bytes={new FileInfo(exportedFile).Length}");
}

await Export(1);
await CheckIdle();
Call("PrepareAlvFailureRecovery", p, targets, exportedFile);
int paused = (int)program.GetField("SapRecoveryQueuePaused", BindingFlags.Static | BindingFlags.NonPublic)!.GetValue(null)!;
if (paused != 0) throw new InvalidOperationException("Recovery refused or cleanup failed; not safe to deploy. Inspect probe log.");
Success(Call("LaunchSapGuiAndExecute", p, true));
Console.WriteLine("FRESH_LOGIN_AFTER_FORCED_RECOVERY_READY");
await Export(2);
await CheckIdle();
// Do not leave an elevated probe's SAP process for the normal interactive API to reuse.
Call("PrepareAlvFailureRecovery", p, targets, exportedFile);
if ((int)program.GetField("SapRecoveryQueuePaused", BindingFlags.Static | BindingFlags.NonPublic)!.GetValue(null)! != 0)
    throw new InvalidOperationException("Final probe session cleanup was not confirmed.");
Console.WriteLine("ALV_RECOVERY_READONLY_E2E_PASS (no SAP save, no production queue run, no network archive)");
return 0;
}
catch (Exception ex)
{
    Console.Error.WriteLine("ALV_RECOVERY_PROBE_FAILED: " + ex.GetBaseException().Message);
    return 1;
}
