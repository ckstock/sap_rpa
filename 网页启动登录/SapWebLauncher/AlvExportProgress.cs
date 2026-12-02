using System;
using System.Diagnostics;
using System.IO;

namespace SapWebLauncher;

sealed class AlvExportProgress
{
    private readonly object gate = new();
    private long? started;
    private readonly TimeSpan timeout;
    public string FilePath { get; private set; }
    public bool Active { get { lock (gate) return started.HasValue; } }

    public AlvExportProgress(string filePath, TimeSpan timeout)
    {
        FilePath = filePath;
        this.timeout = timeout;
    }

    public void Observe(string line)
    {
        lock (gate)
        {
            const string target = "INFO: ALV export target dir=";
            const string submitted = "INFO: submitted ALV export file=";
            if (line.StartsWith(target, StringComparison.OrdinalIgnoreCase) ||
                line.Contains("INFO: start ALV export before", StringComparison.OrdinalIgnoreCase) || line == "ALV_EXPORT_BEGIN")
                started ??= Stopwatch.GetTimestamp();
            if (line.StartsWith(target, StringComparison.OrdinalIgnoreCase))
            {
                int separator = line.IndexOf(", filename=", StringComparison.OrdinalIgnoreCase);
                if (separator > target.Length)
                {
                    try { FilePath = Path.Combine(line[target.Length..separator], line[(separator + ", filename=".Length)..]); }
                    catch (ArgumentException) { }
                }
            }
            if (line.StartsWith(submitted, StringComparison.OrdinalIgnoreCase)) FilePath = line[submitted.Length..].Trim();
            if (line.StartsWith("OUTPUT_FILE=", StringComparison.OrdinalIgnoreCase))
            {
                FilePath = line["OUTPUT_FILE=".Length..].Trim();
                started = null;
            }
        }
    }

    public bool Expired
    {
        get { lock (gate) return started.HasValue && Stopwatch.GetElapsedTime(started.Value) >= timeout; }
    }

    // Also used by the subprocess regression test, with a shorter test-only deadline.
    public static string WaitForExit(Process process, AlvExportProgress progress, TimeSpan processTimeout)
    {
        var elapsed = Stopwatch.StartNew();
        while (!process.WaitForExit(100))
        {
            if (progress.Expired) return "export-timeout";
            if (elapsed.Elapsed >= processTimeout) return "process-timeout";
        }
        return "exited";
    }
}
