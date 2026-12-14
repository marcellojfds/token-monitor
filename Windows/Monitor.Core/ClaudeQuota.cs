using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace TokenMonitor.Core;

public static class ClaudeQuota
{
    private const string CacheFile = "token-monitor-quota.json";

    public static QuotaReport Read(string home, DateTimeOffset now)
    {
        var file = Path.Combine(home, CacheFile);
        try
        {
            using var stream = File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            using var data = JsonDocument.Parse(stream);
            var observed = new DateTimeOffset(File.GetLastWriteTimeUtc(file));
            var limits = data.RootElement.Get("rate_limits");
            var fiveHours = Window(limits.Get("five_hour"), now);
            var week = Window(limits.Get("seven_day"), now);
            return new(fiveHours, week, observed, fiveHours is null && week is null ? QuotaState.Unavailable : QuotaState.Available);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            return new(null, null, now, QuotaState.Unavailable);
        }
    }

    public static string? Capture(string json, string home, DateTimeOffset now)
    {
        using var data = JsonDocument.Parse(json);
        var limits = data.RootElement.Get("rate_limits");
        var snapshot = new Dictionary<string, object>();
        var labels = new List<string>();
        foreach (var (key, label) in new[] { ("five_hour", "5h"), ("seven_day", "7d") })
        {
            var incoming = limits.Get(key);
            if (Window(incoming, now) is not { } window) continue;
            snapshot[key] = new { used_percentage = incoming.Number("used_percentage"), resets_at = incoming.Number("resets_at") };
            labels.Add(label + " " + window.Remaining.ToString("0.#%", CultureInfo.CurrentCulture));
        }
        if (snapshot.Count == 0) return null;
        Directory.CreateDirectory(home);
        WriteAtomically(Path.Combine(home, CacheFile), JsonSerializer.Serialize(new { rate_limits = snapshot }));
        return string.Join(" · ", labels);
    }

    // Claude runs status commands through Git Bash or PowerShell on Windows.
    // PowerShell's encoded command keeps the executable path literal in either shell.
    public static string StatusCommand(string executable)
    {
        var path = executable.Replace("'", "''", StringComparison.Ordinal);
        var script = $$"""
            $start = New-Object System.Diagnostics.ProcessStartInfo
            $start.FileName = '{{path}}'
            $start.Arguments = '--claude-statusline'
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardInput = $true
            $start.RedirectStandardOutput = $true
            $payload = [Console]::In.ReadToEnd()
            $process = [System.Diagnostics.Process]::Start($start)
            try {
                $process.StandardInput.Write($payload)
                $process.StandardInput.Close()
                [Console]::Write($process.StandardOutput.ReadToEnd())
                $process.WaitForExit()
                exit $process.ExitCode
            } finally { $process.Dispose() }
            """;
        return "powershell.exe -NoProfile -NonInteractive -EncodedCommand " +
               Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
    }

    public static bool Connect(string home, string executable)
    {
        var file = Path.Combine(home, "settings.json");
        if (File.Exists(file) && File.ResolveLinkTarget(file, returnFinalTarget: true) is { } linked) file = linked.FullName;
        var command = StatusCommand(executable);
        JsonObject settings;
        try
        {
            settings = JsonNode.Parse(File.ReadAllText(file)) as JsonObject ??
                throw new JsonException("Claude Code settings must be a JSON object.");
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { settings = new(); }
        if (settings.TryGetPropertyValue("statusLine", out var current))
            return current is JsonObject status && status["command"] is JsonValue value &&
                   value.TryGetValue<string>(out var currentCommand) && currentCommand == command;

        settings["statusLine"] = new JsonObject { ["type"] = "command", ["command"] = command };
        Directory.CreateDirectory(home);
        WriteAtomically(file, settings.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) + "\n");
        return true;
    }

    private static QuotaWindow? Window(JsonElement payload, DateTimeOffset now)
    {
        if (payload.Number("used_percentage") is not (>= 0 and <= 100 and var used) ||
            JsonFields.Unix(payload.Number("resets_at")) is not { } reset || reset <= now) return null;
        return new(1 - used / 100, reset);
    }

    private static void WriteAtomically(string file, string content)
    {
        var temporary = file + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(temporary, content);
            File.Move(temporary, file, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }
}
