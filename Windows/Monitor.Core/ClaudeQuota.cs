using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace TokenMonitor.Core;

public static class ClaudeQuota
{
    private const string CacheFile = "token-monitor-quota.json";

    public static QuotaReport Read(string home, DateTimeOffset now, string? stateFile = null)
    {
        var status = ReadStatus(Path.Combine(home, CacheFile), now);
        var native = stateFile is null ? default : ReadNative(stateFile, now);
        var fiveHours = Latest(native.FiveHours, status.FiveHours);
        var week = Latest(native.Week, status.Week);
        var observed = fiveHours?.ObservedAt;
        if (observed is null || week?.ObservedAt > observed) observed = week?.ObservedAt;
        return new(fiveHours, week, observed ?? now, observed is null ? QuotaState.Unavailable : QuotaState.Available);
    }

    private static QuotaWindow? Latest(QuotaWindow? saved, QuotaWindow? captured) =>
        saved is null || captured?.ObservedAt > saved.ObservedAt ? captured : saved;

    private static (QuotaWindow? FiveHours, QuotaWindow? Week) ReadStatus(string path, DateTimeOffset now)
    {
        try
        {
            using var stream = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            var observed = new DateTimeOffset(File.GetLastWriteTimeUtc(stream.SafeFileHandle));
            if (observed > now.AddSeconds(5) || stream.Length > 1024 * 1024) return default;
            using var data = JsonDocument.Parse(stream);
            var limits = data.RootElement.Get("rate_limits");
            if (observed > now) observed = now;
            return (StatusWindow(limits.Get("five_hour"), observed), StatusWindow(limits.Get("seven_day"), observed));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return default; }
    }

    private static double? UsedPercentage(JsonElement window)
    {
        var precise = window.Number("utilization_precise");
        if (precise is >= 0 and <= 100) return precise;
        var rounded = window.Number("utilization");
        return rounded is >= 0 and <= 100 ? rounded : null;
    }

    public static QuotaReport ParseLive(JsonElement payload, DateTimeOffset now)
    {
        if (payload.Get("rate_limits_available").ValueKind != JsonValueKind.True)
            return new(null, null, now, QuotaState.Unavailable);
        var limits = payload.Get("rate_limits");
        if (limits.ValueKind != JsonValueKind.Object)
            return new(null, null, now, QuotaState.Unavailable);

        QuotaWindow? ReadWindow(string key)
        {
            var window = limits.Get(key);
            if (window.ValueKind != JsonValueKind.Object) return null;
            var reset = window.Text("resets_at") is { Length: > 0 } ? window.Date("resets_at") : null;
            return Window(UsedPercentage(window), reset, observed: null);
        }

        var fiveHours = ReadWindow("five_hour");
        var week = ReadWindow("seven_day");
        return new(fiveHours, week, now, fiveHours is null && week is null ? QuotaState.Unavailable : QuotaState.Available);
    }

    private static (QuotaWindow? FiveHours, QuotaWindow? Week) ReadNative(string path, DateTimeOffset now)
    {
        try
        {
            using var stream = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            if (stream.Length > 16 * 1024 * 1024) return default;
            using var data = JsonDocument.Parse(stream);
            var cache = data.RootElement.Get("cachedUsageUtilization");
            if (cache.Text("accountUuid") is { } account && data.RootElement.Get("oauthAccount").Text("accountUuid") != account)
                return default;
            if (cache.Number("fetchedAtMs") is not (> 0 and <= 253402300799999 and var timestamp)) return default;
            var observed = DateTimeOffset.FromUnixTimeMilliseconds((long)timestamp);
            if (observed > now.AddSeconds(5)) return default;
            if (observed > now) observed = now;
            var limits = cache.Get("utilization");

            QuotaWindow? ReadWindow(string key)
            {
                var window = limits.Get(key);
                if (window.ValueKind != JsonValueKind.Object) return null;
                DateTimeOffset? reset = null;
                if (window.Text("resets_at") is { Length: > 0 })
                {
                    reset = window.Date("resets_at");
                    if (reset is not { } parsed || parsed <= observed) return null;
                    reset = parsed;
                }
                return Window(UsedPercentage(window), reset, observed);
            }

            return (ReadWindow("five_hour"), ReadWindow("seven_day"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return default; }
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
            if (StatusWindow(incoming, now) is not { } window || window.ResetsAt is not { } reset || reset <= now) continue;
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

    private static QuotaWindow? StatusWindow(JsonElement payload, DateTimeOffset observed) =>
        JsonFields.Unix(payload.Number("resets_at")) is { } reset && reset > DateTimeOffset.UnixEpoch
            ? Window(payload.Number("used_percentage"), reset, observed) : null;

    private static QuotaWindow? Window(double? percent, DateTimeOffset? reset, DateTimeOffset? observed)
    {
        if (percent is not (>= 0 and <= 100 and var used)) return null;
        if (reset is { } value && value <= DateTimeOffset.UnixEpoch) return null;
        return new(1 - used / 100, reset, observed);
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
