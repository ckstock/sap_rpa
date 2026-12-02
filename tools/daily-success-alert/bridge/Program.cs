using System.Reflection;
using System.Runtime.Loader;
using System.Text;
using System.Text.Json;

if (args.Length != 4 && !(args.Length == 6 && args[4] == "--verify")) return 2;
bool verifyOnly = args.Length == 6;
string root = Path.GetFullPath(args[0]);
string recipient = args[1];
string messageFile = args[2];
string output = args[3];
string phase = verifyOnly ? "accepted" : "preflight";
string ddid = "";
string taskId = verifyOnly ? args[5] : "";
string gatewayUrl = "";
bool fallback = false;
Environment.SetEnvironmentVariable("SAP_RPA_HOME", root);
var result = new Dictionary<string, object?>();
if (verifyOnly) { result["status"] = "accepted"; result["delivery"] = "pending"; }
try
{
    string bin = Path.Combine(root, "bin");
    AssemblyLoadContext.Default.Resolving += (_, name) =>
    {
        string file = Path.Combine(bin, name.Name + ".dll");
        return File.Exists(file) ? AssemblyLoadContext.Default.LoadFromAssemblyPath(file) : null;
    };
    Assembly assembly = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(bin, "SapWebLauncher.dll"));
    Type program = assembly.GetType("SapWebLauncher.Program", true)!;
    object Call(string name, params object?[] values)
    {
        var methods = program.GetMethods(BindingFlags.NonPublic | BindingFlags.Static)
            .Where(method => method.Name == name && method.GetParameters().Length == values.Length).ToArray();
        if (methods.Length != 1) throw new InvalidOperationException("Runtime bridge signature changed: " + name);
        return methods[0].Invoke(null, values)!;
    }
    object Prop(object value, string name) => value.GetType().GetProperty(name)?.GetValue(value)
        ?? throw new InvalidOperationException("Missing runtime property: " + name);
    string Text(object value, string name) => Prop(value, name).ToString() ?? "";
    object parameters = Activator.CreateInstance(assembly.GetType("SapWebLauncher.SapRunParams", true)!)!;
    parameters = Call("ApplyLocalConfig", parameters);
    object connection = Call("BuildSapNcoConnectionConfig", parameters);
    string systemId = Text(connection, "SystemId");
    object config = Call("LoadDingTalkOpenApiConfig", systemId);
    if (!(bool)Prop(config, "HasCredentials")) throw new InvalidOperationException("DingTalk credentials incomplete");
    object gateway = Call("FetchDingTalkGatewayConfig", connection);
    if (!(bool)Prop(gateway, "Success")) throw new InvalidOperationException("SAP gateway configuration lookup failed");
    gatewayUrl = Text(gateway, "BaseUrl");
    object fetcher = Activator.CreateInstance(assembly.GetType("SapWebLauncher.DingTalkUserIdFetcher", true)!, true)!;
    object mapped = fetcher.GetType().GetMethod("Fetch")!.Invoke(fetcher, [connection, recipient])!;
    ddid = Text(mapped, "Ddid").Trim();
    if (ddid.Length == 0) { ddid = recipient; fallback = true; }
    string token = (string)Call("FetchDingTalkOpenApiToken", gatewayUrl, config);
    if (string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException("Empty DingTalk token");
    using var message = JsonDocument.Parse(File.ReadAllText(messageFile, Encoding.UTF8));
    string agentId = Text(config, "AgentId");
    string Url(string path) => gatewayUrl.TrimEnd('/') + "/dingtalk-oa/topapi/message/corpconversation/" + path
        + "?token=" + Uri.EscapeDataString(token);
    string payload = JsonSerializer.Serialize(new
    {
        agent_id = agentId, userid_list = ddid,
        msg = new { msgtype = "markdown", markdown = new
        {
            title = message.RootElement.GetProperty("title").GetString(),
            text = message.RootElement.GetProperty("markdown").GetString()
        }}
    });
    using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
    if (!verifyOnly)
    {
        phase = "sending";
        // A notification POST is deliberately never retried on transport failure.
        using var content = new StringContent(payload, Encoding.UTF8, "application/json");
        using var response = await client.PostAsync(Url("asyncsend_v2"), content);
        string body = await response.Content.ReadAsStringAsync();
        object parsed = Call("ParseDingTalkOpenApiSendResponse", body);
        if (!response.IsSuccessStatusCode || !(bool)Call("DingTalkOpenApiSuccess", parsed))
        {
            result["status"] = "unknown";
            result["reason"] = "Provider did not confirm acceptance; inspect logs before retry";
            result["http_status"] = (int)response.StatusCode;
            result["provider_code"] = Text(parsed, "ErrCode");
        }
        else
        {
            taskId = Text(parsed, "TaskId");
            result["status"] = "accepted";
            result["delivery"] = "pending";
            phase = "accepted";
        }
    }
    if (phase == "accepted" && !string.IsNullOrWhiteSpace(taskId))
    {
        for (int attempt = 0; attempt < 3; attempt++)
        {
            try
            {
                using var query = new StringContent(JsonSerializer.Serialize(new { agent_id = agentId, task_id = taskId }), Encoding.UTF8, "application/json");
                using var deliveryResponse = await client.PostAsync(Url("getsendresult"), query);
                string statusBody = await deliveryResponse.Content.ReadAsStringAsync();
                object statusResult = Call("ParseDingTalkOpenApiSendResponse", statusBody);
                result["delivery_http_status"] = (int)deliveryResponse.StatusCode;
                result["delivery_provider_code"] = Text(statusResult, "ErrCode");
                using var delivery = JsonDocument.Parse(statusBody);
                var lists = DeliveryLists(delivery.RootElement);
                result["delivery_success_count"] = lists.Success.Count;
                result["delivery_failed_count"] = lists.Failed.Count;
                if (deliveryResponse.IsSuccessStatusCode && (bool)Call("DingTalkOpenApiSuccess", statusResult))
                {
                    if (lists.Failed.Contains(ddid))
                    {
                        result["delivery"] = "failed";
                        break;
                    }
                    if (lists.Success.Contains(ddid))
                    {
                        result["status"] = "delivered";
                        result["delivery"] = "confirmed";
                        break;
                    }
                }
            }
            catch { /* Accepted notification remains accepted if status query fails. */ }
            await Task.Delay(1000);
        }
    }
}
catch (Exception ex)
{
    while (ex is TargetInvocationException && ex.InnerException != null) ex = ex.InnerException;
    result["status"] = phase == "preflight" ? "failed_before_send" : phase == "accepted" ? "accepted" : "unknown";
    result["reason"] = phase == "preflight" ? "SAP/gateway/token preflight failed; no message POST attempted" : "Transport/status result requires verification";
    result["error_type"] = ex.GetType().Name;
    // Exception messages may contain credentials or token URLs: never persist them.
}
result["recipient"] = recipient;
result["resolved_ddid"] = ddid;
result["personnel_number_fallback"] = fallback;
result["gateway"] = gatewayUrl;
result["task_id"] = taskId;
Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(output))!);
File.WriteAllText(output, JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true }), new UTF8Encoding(false));
return result.GetValueOrDefault("status")?.ToString() is "accepted" or "delivered" ? 0 : 1;

static (HashSet<string> Success, HashSet<string> Failed) DeliveryLists(JsonElement element)
{
    HashSet<string> success = new(StringComparer.OrdinalIgnoreCase);
    HashSet<string> failed = new(StringComparer.OrdinalIgnoreCase);
    void Walk(JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.String)
        {
            string text = value.GetString()?.Trim() ?? "";
            if (text.StartsWith('{'))
            {
                try { using var nested = JsonDocument.Parse(text); Walk(nested.RootElement); } catch (JsonException) { }
            }
            return;
        }
        if (value.ValueKind != JsonValueKind.Object) return;
        foreach (var property in value.EnumerateObject())
        {
            bool ok = property.Name.Equals("success_user_id_list", StringComparison.OrdinalIgnoreCase);
            bool bad = new[] { "failed_user_id_list", "invalid_user_id_list", "forbidden_user_id_list" }.Contains(property.Name, StringComparer.OrdinalIgnoreCase);
            if ((ok || bad) && property.Value.ValueKind == JsonValueKind.Array)
                foreach (var item in property.Value.EnumerateArray()) (ok ? success : failed).Add(item.ToString());
            if (property.Value.ValueKind is JsonValueKind.Object or JsonValueKind.String) Walk(property.Value);
        }
    }
    Walk(element);
    return (success, failed);
}
