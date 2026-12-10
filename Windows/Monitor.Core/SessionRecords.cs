using System.Text.Json;

namespace TokenMonitor.Core;

internal record Sample(string Key, DateTimeOffset At, Tokens Tokens);

internal sealed class SessionRecords(Provider provider, string path)
{
    private readonly List<Sample> records = [];
    private readonly List<Sample> legacy = [];
    private readonly List<QuotaPoint> quota = [];
    private Tokens? previous;
    private DateTimeOffset? sessionStart;
    private bool fork;
    private bool openAi = true;

    public void Read(JsonElement row)
    {
        if (provider == Provider.Codex)
        {
            ReadCodex(row);
            return;
        }
        var reading = provider switch
        {
            Provider.Antigravity => Antigravity(row),
            Provider.Claude => Claude(row),
            Provider.Kimi => Kimi(row, path),
            Provider.Grok => Grok(row),
            Provider.Qwen => Qwen(row),
            _ => null
        };
        if (reading is { Tokens.Total: > 0 })
            records.Add(reading);
    }

    public (IReadOnlyList<Sample> Samples, IReadOnlyList<QuotaPoint> Quota) Finish()
    {
        if (!openAi) return ([], []);
        var firstRecord = records.Count == 0 ? DateTimeOffset.MaxValue : records.Min(r => r.At);
        records.AddRange(legacy.Where(row => row.At < firstRecord));
        return (records, quota);
    }

    private void ReadCodex(JsonElement row)
    {
        if (row.Date("timestamp") is not { } time) return;
        var payload = row.Get("payload");
        var type = row.Text("type");
        var payloadType = payload.Text("type");
        if (type == "session_meta")
        {
            sessionStart = payload.Date("timestamp") ?? time;
            fork = payload.Text("parent_thread_id") is not null || payload.Text("forked_from_id") is not null;
            openAi = payload.Text("model_provider") is not { } model || model.Equals("openai", StringComparison.OrdinalIgnoreCase);
            return;
        }
        if (type == "token_usage_record" || payloadType == "token_usage_record")
        {
            if (CodexTokens(payload.Get("usage")) is { Total: > 0 } counts)
                records.Add(new("record|" + (payload.Text("response_id") ?? $"{time:O}|{counts}"), time, counts));
            return;
        }
        if (payloadType != "token_count") return;

        var rateLimits = payload.Get("rate_limits");
        if (rateLimits.Text("limit_id") is null or "codex")
        {
            foreach (var key in new[] { "primary", "secondary" })
            {
                var window = rateLimits.Get(key);
                if (window.Number("used_percent") is >= 0 and <= 100 and var used &&
                    window.Count("window_minutes") is 300 or 10080)
                {
                    quota.Add(new((QuotaInterval)window.Count("window_minutes"), time, used / 100,
                                  JsonFields.Unix(window.Number("resets_at") is > 0 and var reset ? reset : null)));
                }
            }
        }

        var info = payload.Get("info");
        var total = CodexTokens(info.Get("total_token_usage"));
        var last = CodexTokens(info.Get("last_token_usage"));
        if (total.HasValue && total == previous) return;
        if (total is { } cumulative && sessionStart is { } start &&
            (time < start || (fork && previous is null && time - start < TimeSpan.FromMilliseconds(50) &&
                              cumulative.Total > (last?.Total ?? 0))))
        {
            previous = cumulative;
            return;
        }
        var tokens = total is { } full && previous is { } old && full.Total >= old.Total
            ? full.IncreaseOver(old) : last ?? total;
        if (total.HasValue) previous = total;
        if (tokens is { Total: > 0 } slice)
            legacy.Add(new($"legacy|{time:O}|{slice}", time, slice));
    }

    private static Tokens? CodexTokens(JsonElement usage) => usage.ValueKind == JsonValueKind.Object
        ? Tokens.Measured(usage.Count("input_tokens"), usage.Count("cached_input_tokens"),
                          usage.Count("output_tokens"), usage.Count("total_tokens")) : null;

    private static Sample? Antigravity(JsonElement row)
    {
        if (row.Text("type") != "PLANNER_RESPONSE" || row.Text("status") != "DONE" ||
            row.Date("created_at") is not { } time ||
            (row.Text("model") is { Length: > 0 } model && !model.StartsWith("gemini", StringComparison.OrdinalIgnoreCase)))
            return null;
        var cached = row.Count("cache_read_tokens");
        var tokens = Tokens.Measured(Tokens.Sum(row.Count("input_tokens"), cached), cached, row.Count("output_tokens"));
        return new($"{time:O}|{row.Count("step_index")}|{tokens}", time, tokens);
    }

    private static Sample? Claude(JsonElement row)
    {
        if (row.Text("type") != "assistant" || row.Date("timestamp") is not { } time) return null;
        var message = row.Get("message");
        if (message.Text("model") == "<synthetic>" ||
            (message.Text("id") ?? row.Text("uuid")) is not { Length: > 0 } id) return null;

        var usage = message.Get("usage");
        var cached = usage.Count("cache_read_input_tokens");
        var input = Tokens.Sum(Tokens.Sum(usage.Count("input_tokens"), cached), usage.Count("cache_creation_input_tokens"));
        var tokens = Tokens.Measured(input, cached, usage.Count("output_tokens"));
        return new($"{id}|{row.Text("requestId")}", time, tokens);
    }

    private static Sample? Kimi(JsonElement row, string source)
    {
        if (row.Text("type") != "usage.record" || row.Text("usageScope") != "turn" ||
            JsonFields.Unix(row.Number("time") / 1000) is not { } time) return null;

        var usage = row.Get("usage");
        var cached = usage.Count("inputCacheRead");
        var input = Tokens.Sum(Tokens.Sum(usage.Count("inputOther"), cached), usage.Count("inputCacheCreation"));
        var tokens = Tokens.Measured(input, cached, usage.Count("output"));
        return new($"{source}|{time:O}|{tokens}", time, tokens);
    }

    private static Sample? Grok(JsonElement row)
    {
        var update = row.Get("params").Get("update");
        if (row.Text("method") != "_x.ai/session/update" || update.Text("sessionUpdate") != "turn_completed" ||
            update.Text("prompt_id") is not { Length: > 0 } id ||
            JsonFields.Unix(row.Number("timestamp")) is not { } time) return null;

        var usage = update.Get("usage");
        if (usage.Number("inputTokens") is not >= 0 || usage.Number("outputTokens") is not >= 0) return null;
        return new(id, time, Tokens.Measured(usage.Count("inputTokens"), usage.Count("cachedReadTokens"),
                                           usage.Count("outputTokens"), usage.Count("totalTokens")));
    }

    private static Sample? Qwen(JsonElement row)
    {
        if (row.Text("type") != "assistant" || row.Text("uuid") is not { Length: > 0 } id ||
            row.Date("timestamp") is not { } time) return null;

        var usage = row.Get("usageMetadata");
        var output = usage.Count("candidatesTokenCount");
        var reported = usage.Count("totalTokenCount");
        if (usage.Number("totalTokenCount") is null)
            output = Tokens.Sum(output, usage.Count("thoughtsTokenCount"));
        return new(id, time, Tokens.Measured(usage.Count("promptTokenCount"), usage.Count("cachedContentTokenCount"),
                                           output, reported));
    }
}
