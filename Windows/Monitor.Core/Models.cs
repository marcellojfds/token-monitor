using System.Globalization;
using System.Text.Json;

namespace TokenMonitor.Core;

public enum Provider { Codex, Antigravity, Claude, Kimi, Grok, OpenCode, Qwen }

public static class Providers
{
    public static string Name(this Provider provider) => provider switch
    {
        Provider.Codex => "OpenAI · Codex",
        Provider.Antigravity => "Gemini · Antigravity (AGY)",
        Provider.Claude => "Claude Code",
        Provider.Kimi => "Kimi Code",
        Provider.Grok => "Grok Build",
        Provider.OpenCode => "OpenCode",
        Provider.Qwen => "Qwen Code",
        _ => provider.ToString()
    };

    public static bool HasQuota(this Provider provider) => provider is Provider.Codex or Provider.Antigravity or Provider.Claude;
}

public readonly record struct Tokens(long Input, long Cached, long Output, long Total)
{
    public static long Sum(long first, long second) => first > long.MaxValue - second ? long.MaxValue : first + second;
    public static Tokens Measured(long input, long cached, long output, long reported = 0) =>
        new(input, Math.Min(input, cached), output, Math.Max(Sum(input, output), reported));

    public static Tokens operator +(Tokens a, Tokens b) =>
        new(Sum(a.Input, b.Input), Sum(a.Cached, b.Cached), Sum(a.Output, b.Output), Sum(a.Total, b.Total));

    public Tokens IncreaseOver(Tokens previous) =>
        new(Math.Max(0, Input - previous.Input), Math.Max(0, Cached - previous.Cached),
            Math.Max(0, Output - previous.Output), Math.Max(0, Total - previous.Total));
}

public enum QuotaInterval { FiveHours = 300, Week = 10080 }
public record QuotaWindow(double Remaining, DateTimeOffset? ResetsAt, DateTimeOffset? ObservedAt = null)
{
    public bool IsHistorical(DateTimeOffset now) =>
        ObservedAt is { } observed && (now - observed >= TimeSpan.FromHours(1) || ResetsAt <= now);
}
public record QuotaPoint(QuotaInterval Interval, DateTimeOffset ObservedAt, double Used, DateTimeOffset? ResetsAt);
public enum QuotaState { Available, MissingCli, UnsupportedCli, Unavailable, TimedOut }
public record QuotaReport(QuotaWindow? FiveHours, QuotaWindow? Week, DateTimeOffset CheckedAt, QuotaState State)
{
    public IEnumerable<QuotaPoint> Points()
    {
        if (FiveHours is { } shortWindow)
            yield return new(QuotaInterval.FiveHours, shortWindow.ObservedAt ?? CheckedAt, 1 - shortWindow.Remaining, shortWindow.ResetsAt);
        if (Week is { } longWindow)
            yield return new(QuotaInterval.Week, longWindow.ObservedAt ?? CheckedAt, 1 - longWindow.Remaining, longWindow.ResetsAt);
    }
}

public sealed class Usage
{
    public const int Hours = 12;
    public Tokens[] Days { get; } = new Tokens[7];
    public Tokens[] RecentHours { get; } = new Tokens[Hours];
    public List<QuotaPoint> QuotaHistory { get; } = [];
    public int Unreadable { get; internal set; }
    public Tokens Today => Days[^1];
    public Tokens Week => Days.Aggregate(new Tokens(), (sum, value) => sum + value);
}

public record Snapshot(DateTimeOffset Updated, IReadOnlyDictionary<Provider, Usage> Local,
                       IReadOnlyDictionary<Guid, Usage> Manual);

public record ManualReading(DateTimeOffset At, long Count);
public record ManualProvider(Guid Id, string Name, List<ManualReading> Readings);
public record Preferences(HashSet<Provider> Enabled, List<ManualProvider> Manual)
{
    public static Preferences Default() => new([Provider.Codex, Provider.Antigravity], []);

    public Preferences Copy() => new([.. Enabled], Manual.Select(item => item with { Readings = [.. item.Readings] }).ToList());
}

public sealed class PreferencesStore(string path)
{
    public Preferences Load()
    {
        try
        {
            var saved = JsonSerializer.Deserialize<Preferences>(File.ReadAllText(path));
            if (saved?.Enabled is not null && saved.Manual is not null)
            {
                return new(saved.Enabled.Where(Enum.IsDefined).ToHashSet(),
                    saved.Manual.Where(item => item is { Readings: not null } && !string.IsNullOrWhiteSpace(item.Name))
                        .DistinctBy(item => item.Id)
                        .Select(item => item with { Readings = item.Readings.Where(r => r is { Count: > 0 }).ToList() })
                        .ToList());
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        return Preferences.Default();
    }

    public void Save(Preferences value)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var staged = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(staged, JsonSerializer.Serialize(value));
            File.Move(staged, path, overwrite: true);
        }
        finally
        {
            File.Delete(staged);
        }
    }
}

internal static class JsonFields
{
    public static JsonElement Get(this JsonElement obj, string name) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(name, out var value) ? value : default;

    public static string? Text(this JsonElement obj, string name) =>
        obj.Get(name) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;

    public static long Count(this JsonElement obj, string name) =>
        obj.Get(name) is { ValueKind: JsonValueKind.Number } value && value.TryGetInt64(out var number)
            ? Math.Max(0, number) : 0;

    public static double? Number(this JsonElement obj, string name) =>
        obj.Get(name) is { ValueKind: JsonValueKind.Number } value && value.TryGetDouble(out var number)
            && double.IsFinite(number) ? number : null;

    public static IEnumerable<JsonElement> Items(this JsonElement array) =>
        array.ValueKind == JsonValueKind.Array ? array.EnumerateArray().ToArray() : [];

    public static DateTimeOffset? Date(this JsonElement obj, string name) =>
        DateTimeOffset.TryParse(obj.Text(name), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date)
            ? date : null;

    public static DateTimeOffset? Unix(double? seconds) =>
        seconds is >= 0 and <= 253402300799 ? DateTimeOffset.UnixEpoch.AddSeconds(seconds.Value) : null;
}
