using System.Globalization;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using TokenMonitor.Core;
using ZstdSharp;

var root = Path.Combine(Path.GetTempPath(), "token-monitor-fixtures-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(root);
try
{
    var now = new DateTimeOffset(DateTime.UtcNow.Date, TimeSpan.Zero).AddHours(8);
    var recent = now.AddMinutes(-90);
    var time = recent.ToString("O", CultureInfo.InvariantCulture);
    var millis = recent.ToUnixTimeMilliseconds();
    var paths = new ProviderPaths(Path.Combine(root, "codex"), Path.Combine(root, "gemini"),
                                  Path.Combine(root, "claude"), Path.Combine(root, "kimi"),
                                  Path.Combine(root, "grok"), Path.Combine(root, "qwen"), Path.Combine(root, "opencode.db"));
    void Write(string relative, params string[] rows)
    {
        var file = Path.Combine(root, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        File.WriteAllLines(file, rows);
    }

    var legacyTime = recent.AddMinutes(-5).ToString("O");
    var response = $$$$$"""{"timestamp":"{{{{{time}}}}}","type":"token_usage_record","payload":{"response_id":"answer","usage":{"input_tokens":120,"cached_input_tokens":90,"output_tokens":10,"total_tokens":130}}}""";
    Write("codex/sessions/rollout-a.jsonl",
        $$$$$"""{"type":"session_meta","timestamp":"{{{{{legacyTime}}}}}","payload":{"model_provider":"openai"}}""",
        $$$$$"""{"timestamp":"{{{{{legacyTime}}}}}","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":20},"total_token_usage":{"input_tokens":20}}}}""",
        response,
        $$$$$"""{"timestamp":"{{{{{time}}}}}","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":26}},"info":{"last_token_usage":{"input_tokens":120},"total_token_usage":{"input_tokens":140}}}}""",
        "{incomplete");
    var archived = Path.Combine(paths.Codex, "archived_sessions");
    Directory.CreateDirectory(archived);
    using (var archivedFile = File.Create(Path.Combine(archived, "rollout-copy.jsonl.zst")))
    using (var stream = new CompressionStream(archivedFile))
    using (var writer = new StreamWriter(stream))
    {
        writer.WriteLine(response);
    }
    Write("codex/sessions/rollout-third-party.jsonl",
        $$$$$"""{"type":"session_meta","timestamp":"{{{{{time}}}}}","payload":{"model_provider":"custom"}}""",
        response.Replace("answer", "third-party"));

    var planner = $$$$$"""{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"{{{{{time}}}}}","input_tokens":15,"cache_read_tokens":4,"output_tokens":5}""";
    Write("gemini/antigravity/brain/session/.system_generated/logs/transcript.jsonl", planner);
    Write("gemini/antigravity/brain/session/.system_generated/logs/transcript_full.jsonl", planner.Replace("15", "1000"));
    Write("gemini/antigravity-cli/brain/copied/.system_generated/logs/transcript.jsonl", planner);
    Write("claude/projects/session/a.jsonl",
        $$$$$"""{"type":"assistant","timestamp":"{{{{{time}}}}}","message":{"id":"first","model":"claude","usage":{"input_tokens":20,"cache_read_input_tokens":8,"cache_creation_input_tokens":3,"output_tokens":1}}}""");
    Write("claude/projects/session/b.jsonl",
        $$$$$"""{"type":"assistant","timestamp":"{{{{{time}}}}}","message":{"id":"first","model":"claude","usage":{"input_tokens":20,"cache_read_input_tokens":8,"cache_creation_input_tokens":3,"output_tokens":5}}}""");
    Write("kimi/sessions/one/wire.jsonl",
        $$$$$"""{"type":"usage.record","usageScope":"turn","time":{{{{{millis}}}}},"usage":{"inputOther":20,"inputCacheRead":8,"inputCacheCreation":3,"output":5}}""");
    var grok = $$$$$"""{"timestamp":{{{{{recent.ToUnixTimeSeconds()}}}}},"method":"_x.ai/session/update","params":{"update":{"sessionUpdate":"turn_completed","prompt_id":"turn","usage":{"inputTokens":100,"cachedReadTokens":75,"outputTokens":20,"totalTokens":120}}}}""";
    Write("grok/sessions/project/first/updates.jsonl", grok, grok.Replace("turn_completed", "context_update"));
    Write("grok/sessions/project/fork/updates.jsonl", grok);
    var qwen = $$$$$"""{"uuid":"assistant","timestamp":"{{{{{time}}}}}","type":"assistant","usageMetadata":{"promptTokenCount":85,"cachedContentTokenCount":55,"candidatesTokenCount":4,"thoughtsTokenCount":11,"totalTokenCount":100}}""";
    Write("qwen/projects/project/chats/a.jsonl", qwen);
    Write("qwen/tmp/project/chats/b.jsonl", qwen);
    Write("qwen/projects/project/other.jsonl", qwen.Replace("\"uuid\":\"assistant\"", "\"uuid\":\"ignored\""));

    using (var database = new SqliteConnection(new SqliteConnectionStringBuilder
           { DataSource = paths.OpenCodeDatabase, Pooling = false }.ToString()))
    {
        database.Open();
        using var command = database.CreateCommand();
        command.CommandText = """
            PRAGMA journal_mode = WAL;
            CREATE TABLE session (id TEXT, fork_session_id TEXT, time_created INTEGER);
            CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session VALUES ('base', NULL, $at - 10), ('fork', 'base', $at + 10);
            INSERT INTO session_message VALUES
                ('first', 'base', 'assistant', $at, $tokens),
                ('duplicate', 'fork', 'assistant', $at, $tokens),
                ('user', 'base', 'user', $at, $tokens),
                ('empty', 'base', 'assistant', $at, '{}'),
                ('broken', 'base', 'assistant', $at, '{broken'),
                ('future', 'base', 'assistant', $future, $tokens);
            """;
        command.Parameters.AddWithValue("$at", millis);
        command.Parameters.AddWithValue("$future", now.AddMinutes(1).ToUnixTimeMilliseconds());
        command.Parameters.AddWithValue("$tokens", """{"tokens":{"input":100,"output":20,"reasoning":4,"cache":{"read":60,"write":16}}}""");
        command.ExecuteNonQuery();
    }

    var manualId = Guid.NewGuid();
    var prefs = new Preferences(Enum.GetValues<Provider>().ToHashSet(), [new(manualId, "Other", [new(recent, 99)])]);
    var store = new PreferencesStore(Path.Combine(root, "settings", "settings.json"));
    store.Save(prefs);
    prefs = store.Load();
    var reader = new UsageReader(paths);
    var result = reader.Read(prefs, now, TimeZoneInfo.Utc);
    var totals = new Dictionary<Provider, long> { [Provider.Codex] = 150, [Provider.Antigravity] = 24,
        [Provider.Claude] = 36, [Provider.Kimi] = 36, [Provider.Grok] = 120, [Provider.OpenCode] = 200, [Provider.Qwen] = 100 };
    foreach (var (provider, expected) in totals)
    {
        var usage = result.Local[provider];
        Check(usage.Today.Total == expected, $"{provider} today, expected {expected}, got {usage.Today.Total}");
        Check(usage.Week.Total == expected && usage.RecentHours[10].Total == expected, $"{provider} week and 12h");
    }

    Check(result.Local[Provider.Codex].QuotaHistory.Single().Used == 0.26, "Codex recorded quota history");
    Check(result.Manual[manualId].Today.Total == 99, "manual entries persist");
    Check(reader.Read(Preferences.Default(), now, TimeZoneInfo.Utc).Local.Keys.Order()
        .SequenceEqual(new[] { Provider.Codex, Provider.Antigravity }), "extra providers are opt-in");
    Write("grok/sessions/project/first/updates.jsonl", grok, grok.Replace("prompt_id\":\"turn", "prompt_id\":\"new-turn"));
    Check(reader.Read(prefs, now, TimeZoneInfo.Utc).Local[Provider.Grok].Today.Total == 240, "changed transcript refresh");

    using var codex = JsonDocument.Parse("""
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":42,"windowDurationMins":300,"resetsAt":0},
         "secondary":{"usedPercent":65,"windowDurationMins":10080,"resetsAt":1893456000}}}
        """);
    var codexQuota = QuotaClient.ParseCodex(codex.RootElement, now);
    Check(codexQuota.FiveHours?.ResetsAt is null && codexQuota.Week?.Remaining == 0.35, "Codex live limits");
    using var agy = JsonDocument.Parse("""
        {"command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[
        {"window":"5h","remaining_fraction":0.91,"reset_time":"2026-12-10T16:04:00Z"},
        {"window":"weekly","remainingFraction":0.65}]}]}}}
        """);
    var agyQuota = QuotaClient.ParseAntigravity(agy.RootElement, now);
    Check(agyQuota.FiveHours?.Remaining == 0.91 && agyQuota.Week?.Remaining == 0.65, "AGY live limits");
    Check(!QuotaClient.SupportsAntigravityQuota("v1.1.10") && QuotaClient.SupportsAntigravityQuota("agy v1.1.11"),
          "old Antigravity CLIs must never receive a quota prompt");
    var nativeFile = Path.Combine(root, "claude-state.json");
    var fetched = now.AddHours(-2);
    string NativeState(string activeAccount) => JsonSerializer.Serialize(new
    {
        oauthAccount = new { accountUuid = activeAccount },
        cachedUsageUtilization = new
        {
            accountUuid = "fixture-account",
            fetchedAtMs = fetched.ToUnixTimeMilliseconds(),
            utilization = new
            {
                five_hour = new { utilization = 20, resets_at = now.AddHours(-1) },
                seven_day = new { utilization = 45, resets_at = now.AddDays(1) }
            }
        }
    });
    File.WriteAllText(nativeFile, NativeState("fixture-account"));
    var saved = ClaudeQuota.Read(paths.Claude, now, nativeFile);
    Check(saved.CheckedAt == fetched && saved.FiveHours is { Remaining: 0.8 } shortWindow &&
          shortWindow.IsHistorical(now) && saved.Week?.Remaining == 0.55,
          "Claude quotas survive a closed terminal and expired windows are historical");

    var latestStatus = JsonSerializer.Serialize(new
    {
        rate_limits = new { five_hour = new { used_percentage = 10, resets_at = now.AddHours(2).ToUnixTimeSeconds() } }
    });
    ClaudeQuota.Capture(latestStatus, paths.Claude, now);
    File.SetLastWriteTimeUtc(Path.Combine(paths.Claude, "token-monitor-quota.json"), now.UtcDateTime);
    var combined = ClaudeQuota.Read(paths.Claude, now, nativeFile);
    Check(combined.FiveHours?.ObservedAt == now && combined.Week?.ObservedAt == fetched,
          "Claude picks the most recent reading for each window");
    File.WriteAllText(nativeFile, NativeState("different-account"));
    Check(ClaudeQuota.Read(paths.Claude, now, nativeFile).Week is null, "Claude ignores another account's native cache");

    var nullResetNative = JsonSerializer.Serialize(new
    {
        oauthAccount = new { accountUuid = "fixture-account" },
        cachedUsageUtilization = new
        {
            accountUuid = "fixture-account",
            fetchedAtMs = fetched.ToUnixTimeMilliseconds(),
            utilization = new
            {
                five_hour = new { utilization = 0, utilization_precise = 0, resets_at = (string?)null },
                seven_day = new { utilization = 17, utilization_precise = 16.2, resets_at = now.AddDays(1) }
            }
        }
    });
    File.WriteAllText(nativeFile, nullResetNative);
    var idleNative = ClaudeQuota.Read(paths.Claude, now, nativeFile);
    Check(idleNative.FiveHours is { Remaining: 1.0, ResetsAt: null } &&
          idleNative.Week is not null && Math.Abs(idleNative.Week.Remaining - 0.838) < 0.0001,
          "Claude native cache preserves idle 5h window with null reset and precise utilization");

    using var liveAvailable = JsonDocument.Parse(JsonSerializer.Serialize(new
    {
        rate_limits_available = true,
        rate_limits = new
        {
            five_hour = new { utilization = 0, utilization_precise = 0, resets_at = (string?)null },
            seven_day = new { utilization = 17, utilization_precise = 16.2, resets_at = now.AddDays(2) }
        }
    }));
    var liveReport = ClaudeQuota.ParseLive(liveAvailable.RootElement, now);
    Check(liveReport.State == QuotaState.Available &&
          liveReport.FiveHours is { Remaining: 1.0, ResetsAt: null, ObservedAt: null } &&
          liveReport.Week is { ObservedAt: null } liveWeek &&
          Math.Abs(liveWeek.Remaining - 0.838) < 0.0001,
          "Claude live payload uses precise utilization and marks readings as live");

    using var liveUnavailable = JsonDocument.Parse("""{"rate_limits_available":false}""");
    Check(ClaudeQuota.ParseLive(liveUnavailable.RootElement, now).State == QuotaState.Unavailable,
          "Claude live payload reports unavailable when rate limits are unavailable");
    Console.WriteLine("Windows core fixtures passed for all seven providers, quota decoding, and preferences.");
}
finally
{
    Directory.Delete(root, recursive: true);
}

static void Check(bool condition, string description)
{
    if (!condition) throw new InvalidOperationException(description);
}
