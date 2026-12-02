using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Linq;
using System.Runtime.InteropServices;

namespace SapWebLauncher;

// Capture identities before export so a blocked SAP COM server is not needed for recovery.
sealed class SapGuiRecoveryTargets
{
    private readonly List<(int Pid, long Started, string System, string Client, string User)> sessions = new();
    private bool complete;
    private bool invalid;

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    public void Observe(string line)
    {
        if (line == "ALV_RECOVERY_SNAPSHOT_BEGIN")
        {
            sessions.Clear();
            complete = false;
            invalid = false;
            return;
        }
        if (line == "ALV_RECOVERY_SNAPSHOT_END")
        {
            complete = !invalid;
            return;
        }
        const string prefix = "ALV_RECOVERY_SESSION=";
        if (!line.StartsWith(prefix, StringComparison.Ordinal)) return;
        string[] fields = line[prefix.Length..].Split('|');
        if (fields.Length != 4) { invalid = true; return; }
        try
        {
            string handle = fields[0].Trim();
            long value = handle.StartsWith("&H", StringComparison.OrdinalIgnoreCase)
                ? long.Parse(handle[2..], NumberStyles.HexNumber, CultureInfo.InvariantCulture)
                : long.Parse(handle, CultureInfo.InvariantCulture);
            if (GetWindowThreadProcessId(new IntPtr(value), out uint id) == 0 || id == 0) { invalid = true; return; }
            using var process = Process.GetProcessById(checked((int)id));
            sessions.Add((process.Id, process.StartTime.ToUniversalTime().Ticks, fields[1], fields[2], fields[3]));
        }
        catch (Exception) { invalid = true; }
    }

    public bool TerminateTargets(string systems, string client, string user, Action<string> log)
    {
        if (!complete || sessions.Count == 0 || string.IsNullOrWhiteSpace(client) || string.IsNullOrWhiteSpace(user))
        {
            log("SAP forced process cleanup refused: no complete pre-export identity snapshot.");
            return false;
        }
        string[] acceptedSystems = systems.Split('|', StringSplitOptions.RemoveEmptyEntries);
        if (acceptedSystems.Length == 0) return false;
        using var current = Process.GetCurrentProcess();
        bool safe = true;
        bool foundTarget = false;
        foreach (var group in sessions.GroupBy(session => session.Pid))
        {
            bool target = group.Any(session =>
                acceptedSystems.Contains(session.System, StringComparer.OrdinalIgnoreCase) &&
                session.Client.Equals(client, StringComparison.OrdinalIgnoreCase) &&
                session.User.Equals(user, StringComparison.OrdinalIgnoreCase));
            if (!target) continue;
            foundTarget = true;
            bool allTarget = group.All(session =>
                acceptedSystems.Contains(session.System, StringComparer.OrdinalIgnoreCase) &&
                session.Client.Equals(client, StringComparison.OrdinalIgnoreCase) &&
                session.User.Equals(user, StringComparison.OrdinalIgnoreCase));
            if (!allTarget)
            {
                log($"SAP forced process cleanup refused mixed-identity process pid={group.Key}");
                safe = false;
                continue;
            }
            try
            {
                using var process = Process.GetProcessById(group.Key);
                if (process.StartTime.ToUniversalTime().Ticks != group.First().Started ||
                    process.SessionId != current.SessionId ||
                    !(process.ProcessName.Equals("sapgui", StringComparison.OrdinalIgnoreCase) ||
                      process.ProcessName.Equals("saplogon", StringComparison.OrdinalIgnoreCase)))
                {
                    log($"SAP forced cleanup refused changed or shared launcher process pid={group.Key}");
                    safe = false;
                    continue;
                }
                process.Kill();
                bool exited = process.WaitForExit(10_000);
                log($"SAP forced process cleanup pid={group.Key}; exited={exited}");
                safe &= exited;
            }
            catch (ArgumentException) { /* The captured SAP process already exited. */ }
            catch (Exception ex)
            {
                safe = false;
                log($"SAP forced process cleanup failed pid={group.Key}: {ex.Message}");
            }
        }
        return safe && foundTarget;
    }
}
