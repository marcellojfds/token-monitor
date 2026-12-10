using System.Text.Json;
using Microsoft.Data.Sqlite;
using ZstdSharp;

namespace TokenMonitor.Core;

public sealed class UsageReader(ProviderPaths paths)
{
    private sealed record CachedFile(DateTime LastWrite, long Length, IReadOnlyList<Sample> Samples, IReadOnlyList<QuotaPoint> Quota);

    private static readonly EnumerationOptions ScanOptions = new()
    {
        RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint
    };

    private readonly Dictionary<(Provider, string), CachedFile> cache = [];

    // Accessed by a single worker at a time.
    public Snapshot Read(Preferences preferences, DateTimeOffset now, TimeZoneInfo? zone = null)
    {
        zone ??= TimeZoneInfo.Local;
        var endDay = TimeZoneInfo.ConvertTime(now, zone).Date;
        var firstDay = endDay.AddDays(-6);
        var recentStart = now.AddHours(-Usage.Hours);
        // Scan conservatively across midnight offset changes. Day buckets below
        // still use the local calendar, including zones where midnight is skipped.
        var lowerBound = new DateTimeOffset(firstDay, TimeSpan.Zero).AddHours(-24);
        if (recentStart < lowerBound) lowerBound = recentStart;
        var seenFiles = new HashSet<(Provider, string)>();

        void Add(Usage usage, DateTimeOffset observed, Tokens tokens)
        {
            if (observed > now || observed < lowerBound) return;
            var day = (TimeZoneInfo.ConvertTime(observed, zone).Date - firstDay).Days;
            if (day >= 0 && day < usage.Days.Length) usage.Days[day] += tokens;
            if (observed >= recentStart)
            {
                var hour = Math.Min(Usage.Hours - 1, (int)(observed - recentStart).TotalHours);
                usage.RecentHours[hour] += tokens;
            }
        }

        var local = new Dictionary<Provider, Usage>();
        foreach (var provider in preferences.Enabled)
        {
            var usage = new Usage();
            local[provider] = usage;
            if (provider == Provider.OpenCode)
            {
                if (File.Exists(paths.OpenCodeDatabase))
                {
                    try
                    {
                        foreach (var (at, tokens) in ReadOpenCode(paths.OpenCodeDatabase, lowerBound, now))
                            Add(usage, at, tokens);
                    }
                    catch (SqliteException) { usage.Unreadable++; }
                }
                continue;
            }

            var samples = new Dictionary<string, Sample>(StringComparer.Ordinal);
            var quota = new HashSet<QuotaPoint>();
            try
            {
                foreach (var path in Files(provider))
                {
                    try
                    {
                        var file = new FileInfo(path);
                        if (!file.Exists || file.LastWriteTimeUtc < lowerBound.UtcDateTime) continue;
                        var key = (provider, file.FullName);
                        seenFiles.Add(key);
                        if (!cache.TryGetValue(key, out var data) || data.LastWrite != file.LastWriteTimeUtc || data.Length != file.Length)
                        {
                            data = Parse(file, provider);
                            cache[key] = data;
                        }

                        foreach (var sample in data.Samples)
                        {
                            if (sample.At < lowerBound || sample.At > now) continue;
                            // Claude streams amendments under one message ID, often across a copied session.
                            if (!samples.TryGetValue(sample.Key, out var prior) ||
                                (provider == Provider.Claude && sample.Tokens.Total > prior.Tokens.Total))
                                samples[sample.Key] = sample;
                        }
                        foreach (var point in data.Quota)
                            if (point.ObservedAt >= recentStart && point.ObservedAt <= now) quota.Add(point);
                    }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException or ZstdException)
                    {
                        usage.Unreadable++;
                    }
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { usage.Unreadable++; }

            foreach (var sample in samples.Values) Add(usage, sample.At, sample.Tokens);
            usage.QuotaHistory.AddRange(quota.OrderBy(q => q.ObservedAt));
        }

        foreach (var key in cache.Keys.Where(key => !seenFiles.Contains(key)).ToArray()) cache.Remove(key);

        var manual = new Dictionary<Guid, Usage>();
        foreach (var item in preferences.Manual)
        {
            var usage = new Usage();
            foreach (var reading in item.Readings)
                Add(usage, reading.At, new(0, 0, 0, reading.Count));
            manual[item.Id] = usage;
        }
        return new(now, local, manual);
    }

    private IEnumerable<string> Files(Provider provider) => provider switch
    {
        Provider.Codex => new[] { "sessions", "archived_sessions" }.SelectMany(folder => Enumerate(Path.Combine(paths.Codex, folder), "rollout-*"))
            .Where(file => file.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase) || file.EndsWith(".jsonl.zst", StringComparison.OrdinalIgnoreCase)),
        Provider.Antigravity => new[] { "antigravity", "antigravity-cli" }.SelectMany(folder => AntigravityFiles(Path.Combine(paths.Gemini, folder, "brain"))),
        Provider.Claude => Enumerate(Path.Combine(paths.Claude, "projects"), "*.jsonl"),
        Provider.Kimi => Enumerate(Path.Combine(paths.Kimi, "sessions"), "wire.jsonl"),
        Provider.Grok => Enumerate(Path.Combine(paths.Grok, "sessions"), "updates.jsonl"),
        Provider.Qwen => new[] { "projects", "tmp" }.SelectMany(folder => Enumerate(Path.Combine(paths.Qwen, folder), "*.jsonl"))
            .Where(file => string.Equals(Path.GetFileName(Path.GetDirectoryName(file)), "chats", StringComparison.OrdinalIgnoreCase)),
        _ => []
    };

    private static IEnumerable<string> Enumerate(string folder, string name) =>
        Directory.Exists(folder) ? Directory.EnumerateFiles(folder, name, ScanOptions) : [];

    private static IEnumerable<string> AntigravityFiles(string folder)
    {
        if (!Directory.Exists(folder)) yield break;
        foreach (var session in Directory.EnumerateDirectories(folder, "*", new EnumerationOptions
                 { IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint }))
        {
            var logs = Path.Combine(session, ".system_generated", "logs");
            var compact = Path.Combine(logs, "transcript.jsonl");
            var full = Path.Combine(logs, "transcript_full.jsonl");
            if (File.Exists(compact)) yield return compact;
            else if (File.Exists(full)) yield return full;
        }
    }

    private static CachedFile Parse(FileInfo file, Provider provider)
    {
        using var source = new FileStream(file.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var unpacked = file.Extension.Equals(".zst", StringComparison.OrdinalIgnoreCase)
            ? new DecompressionStream(source) : null;
        using var stream = new StreamReader(unpacked ?? (Stream)source);
        var records = new SessionRecords(provider, file.FullName);
        while (stream.ReadLine() is { } line)
        {
            if (line.Length == 0) continue;
            try
            {
                using var doc = JsonDocument.Parse(line);
                records.Read(doc.RootElement);
            }
            catch (JsonException) { } // A CLI may still be writing the last line.
        }
        var (samples, quota) = records.Finish();
        return new(file.LastWriteTimeUtc, file.Length, samples, quota);
    }

    private const string CurrentOpenCode = """
        SELECT m.time_created, json_extract(m.data, '$.tokens.input'), json_extract(m.data, '$.tokens.output'),
               json_extract(m.data, '$.tokens.reasoning'), json_extract(m.data, '$.tokens.cache.read'),
               json_extract(m.data, '$.tokens.cache.write')
        FROM session_message AS m JOIN session AS s ON s.id = m.session_id
        WHERE m.time_created BETWEEN $start AND $end AND m.type = 'assistant'
          AND (s.fork_session_id IS NULL OR m.time_created >= s.time_created)
          AND json_valid(m.data) AND json_type(m.data, '$.tokens') = 'object'
        """;

    private const string LegacyOpenCode = """
        SELECT time_created, json_extract(data, '$.tokens.input'), json_extract(data, '$.tokens.output'),
               json_extract(data, '$.tokens.reasoning'), json_extract(data, '$.tokens.cache.read'),
               json_extract(data, '$.tokens.cache.write')
        FROM message
        WHERE time_created BETWEEN $start AND $end AND json_valid(data)
          AND json_extract(data, '$.role') = 'assistant' AND json_type(data, '$.tokens') = 'object'
        """;

    private static IReadOnlyList<(DateTimeOffset, Tokens)> ReadOpenCode(string file, DateTimeOffset start, DateTimeOffset end)
    {
        var settings = new SqliteConnectionStringBuilder
        {
            DataSource = file, Mode = SqliteOpenMode.ReadOnly, Pooling = false, DefaultTimeout = 1
        };
        using var database = new SqliteConnection(settings.ToString());
        database.Open();
        using var command = database.CreateCommand();
        command.CommandText = """
            SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = 'session_message')
            """;
        command.CommandText = Convert.ToInt64(command.ExecuteScalar()) != 0 ? CurrentOpenCode : LegacyOpenCode;
        command.Parameters.AddWithValue("$start", start.ToUnixTimeMilliseconds());
        command.Parameters.AddWithValue("$end", end.ToUnixTimeMilliseconds());
        using var rows = command.ExecuteReader();
        var result = new List<(DateTimeOffset, Tokens)>();

        long Count(int column) => rows.IsDBNull(column) ? 0 : Math.Max(0, rows.GetInt64(column));
        while (rows.Read())
        {
            if (JsonFields.Unix(rows.GetInt64(0) / 1000.0) is not { } at) continue;
            var cache = Tokens.Sum(Count(4), Count(5));
            var tokens = Tokens.Measured(Tokens.Sum(Count(1), cache), cache, Tokens.Sum(Count(2), Count(3)));
            if (tokens.Total > 0) result.Add((at, tokens));
        }
        return result;
    }
}
