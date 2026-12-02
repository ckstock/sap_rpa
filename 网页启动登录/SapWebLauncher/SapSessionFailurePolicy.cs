using System;

namespace SapWebLauncher;

static class SapSessionFailurePolicy
{
    // Infrastructure failures must not be propagated through every queued business task.
    public static bool IsSessionFailure(string message)
    {
        if (string.IsNullOrWhiteSpace(message)) return false;
        string[] markers =
        {
            "maximum user idle time exceeded", "auto logout", "SAP login recently failed",
            "SAP login did not produce a ready scripting session", "logged-in SAP GUI session not ready",
            "logged-in target SAP session not found", "SAP GUI is waiting at a login or multi-logon dialog",
            "target login session is not ready", "SAP GUI login dialog was handled but target session is still not ready",
            "SAP login config did not produce", "SAP 登录配置不完整", "未找到 sapshcut.exe",
            "RPC server is unavailable", "RPC服务器不可用", "RPC 服务器不可用",
            "object invoked has disconnected from its clients", "remote server machine does not exist or is unavailable"
        };
        foreach (string marker in markers)
            if (message.Contains(marker, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }
}
