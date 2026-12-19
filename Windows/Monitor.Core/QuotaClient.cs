using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TokenMonitor.Core;

public static class QuotaClient
{
    public static async Task<QuotaReport> ReadAsync(Provider provider, CancellationToken cancellationToken = default)
    {
        QuotaReport State(QuotaState state) => new(null, null, DateTimeOffset.Now, state);
        if (provider == Provider.Claude)
        {
            QuotaReport Cached() => ClaudeQuota.Read(ProviderPaths.ClaudeHome, DateTimeOffset.Now, ProviderPaths.ClaudeStateFile);
            var claudeExe = FindExecutable(Provider.Claude);
            if (claudeExe is null)
            {
                var saved = Cached();
                return saved.State == QuotaState.Available ? saved : State(QuotaState.MissingCli);
            }
            QuotaReport live;
            using var claudeDeadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            claudeDeadline.CancelAfter(TimeSpan.FromSeconds(18));
            try
            {
                live = await ReadClaudeAsync(claudeExe, claudeDeadline.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
            {
                live = State(QuotaState.TimedOut);
            }
            catch (Exception e) when (e is IOException or Win32Exception or JsonException or UnauthorizedAccessException)
            {
                live = State(QuotaState.Unavailable);
            }
            if (live.State == QuotaState.Available) return live;
            var fallback = Cached();
            return fallback.State == QuotaState.Available ? fallback : live;
        }
        if (!provider.HasQuota()) return State(QuotaState.Unavailable);
        var executable = FindExecutable(provider);
        if (executable is null) return State(QuotaState.MissingCli);
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        deadline.CancelAfter(TimeSpan.FromSeconds(18));
        var token = deadline.Token;
        try
        {
            if (provider == Provider.Codex) return await ReadCodexAsync(executable, token).ConfigureAwait(false);

            // Older AGY releases treat /usage as a prompt.
            using var versionDeadline = CancellationTokenSource.CreateLinkedTokenSource(token);
            versionDeadline.CancelAfter(TimeSpan.FromSeconds(5));
            var versionText = await RunAsync(executable, ["--version"], versionDeadline.Token).ConfigureAwait(false);
            if (!SupportsAntigravityQuota(versionText)) return State(QuotaState.UnsupportedCli);
            var json = await RunAsync(executable, ["-p", "/usage", "--output-format", "json", "--print-timeout", "12s"], token)
                .ConfigureAwait(false);
            using var data = JsonDocument.Parse(json);
            return ParseAntigravity(data.RootElement, DateTimeOffset.Now);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return State(QuotaState.TimedOut);
        }
        catch (Exception e) when (e is IOException or Win32Exception or JsonException or UnauthorizedAccessException)
        {
            return State(QuotaState.Unavailable);
        }
    }

    public static bool SupportsAntigravityQuota(string text)
    {
        var match = Regex.Match(text.Trim(), @"^(?:agy\s+)?v?(\d+\.\d+\.\d+)(?=\s|$)", RegexOptions.IgnoreCase);
        return match.Success && Version.TryParse(match.Groups[1].Value, out var version) && version >= new Version(1, 1, 11);
    }

    public static QuotaReport ParseCodex(JsonElement response, DateTimeOffset now)
    {
        var limits = response.Get("rateLimitsByLimitId").Get("codex");
        if (limits.ValueKind != JsonValueKind.Object) limits = response.Get("rateLimits");
        if (limits.Text("limitId") is not (null or "codex"))
            return new(null, null, now, QuotaState.Unavailable);

        var windows = new[] { limits.Get("primary"), limits.Get("secondary") };
        QuotaWindow? Window(int minutes)
        {
            var value = windows.FirstOrDefault(window => window.Count("windowDurationMins") == minutes);
            if (value.Number("usedPercent") is not (>= 0 and <= 100 and var used)) return null;
            var reset = value.Number("resetsAt");
            return new(1 - used / 100, reset > 0 ? JsonFields.Unix(reset) : null);
        }
        return Report(Window(300), Window(10080), now);
    }

    public static QuotaReport ParseAntigravity(JsonElement response, DateTimeOffset now)
    {
        var command = response.Get("command");
        if (command.Text("name") is not ("usage" or "quota")) return new(null, null, now, QuotaState.Unavailable);
        var gemini = command.Get("data").Get("groups").Items().FirstOrDefault(
            group => group.Text("name")?.Contains("gemini", StringComparison.OrdinalIgnoreCase) == true);
        var buckets = gemini.Get("buckets").Items().ToArray();
        QuotaWindow? Window(string label)
        {
            var value = buckets.FirstOrDefault(bucket => bucket.Text("window") == label);
            // AGY builds have used both styles of field names.
            var remaining = value.Number("remainingFraction") ?? value.Number("remaining_fraction");
            if (remaining is not (>= 0 and <= 1 and var left)) return null;
            var reset = value.Date("resetTime") ?? value.Date("reset_time");
            return new(left, reset > DateTimeOffset.UnixEpoch ? reset : null);
        }
        return Report(Window("5h"), Window("weekly"), now);
    }

    private static QuotaReport Report(QuotaWindow? shortWindow, QuotaWindow? week, DateTimeOffset now) =>
        new(shortWindow, week, now, shortWindow is null && week is null ? QuotaState.Unavailable : QuotaState.Available);

    private static async Task<QuotaReport> ReadCodexAsync(string executable, CancellationToken token)
    {
        using var process = Start(executable, ["app-server", "--stdio"], withInput: true);
        using var lifetime = token.Register(() => Stop(process));
        var stderr = process.StandardError.ReadToEndAsync(token);
        try
        {
            async Task Send(object message)
            {
                await process.StandardInput.WriteLineAsync(JsonSerializer.Serialize(message).AsMemory(), token).ConfigureAwait(false);
                await process.StandardInput.FlushAsync(token).ConfigureAwait(false);
            }

            async Task<JsonElement> Reply(int id)
            {
                while (await process.StandardOutput.ReadLineAsync(token).ConfigureAwait(false) is { } line)
                {
                    using var doc = JsonDocument.Parse(line);
                    if (doc.RootElement.Count("id") != id) continue;
                    var reply = doc.RootElement.Get("result");
                    if (reply.ValueKind != JsonValueKind.Object) throw new IOException("Missing Codex RPC result.");
                    return reply.Clone();
                }
                throw new IOException("Codex app-server closed its output.");
            }

            await Send(new { id = 1, method = "initialize", @params = new { clientInfo = new { name = "monitor_tokens", version = "1.5.0" } } });
            await Reply(1).ConfigureAwait(false);
            await Send(new { method = "initialized" }).ConfigureAwait(false);
            await Send(new { id = 2, method = "account/rateLimits/read", @params = new { excludeResetCreditDetails = true } }).ConfigureAwait(false);
            return ParseCodex(await Reply(2).ConfigureAwait(false), DateTimeOffset.Now);
        }
        finally
        {
            Stop(process);
            try { await stderr.ConfigureAwait(false); }
            catch (Exception e) when (e is IOException or OperationCanceledException) { }
            token.ThrowIfCancellationRequested();
        }
    }

    private static async Task<QuotaReport> ReadClaudeAsync(string executable, CancellationToken token)
    {
        using var process = Start(executable,
            ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
             "--verbose", "--no-session-persistence", "--safe-mode"],
            withInput: true);
        using var lifetime = token.Register(() => Stop(process));
        var stderr = process.StandardError.ReadToEndAsync(token);
        try
        {
            async Task Send(object message)
            {
                await process.StandardInput.WriteLineAsync(JsonSerializer.Serialize(message).AsMemory(), token).ConfigureAwait(false);
                await process.StandardInput.FlushAsync(token).ConfigureAwait(false);
            }

            async Task<JsonElement> ControlReply(string requestId)
            {
                while (await process.StandardOutput.ReadLineAsync(token).ConfigureAwait(false) is { } line)
                {
                    using var doc = JsonDocument.Parse(line);
                    if (doc.RootElement.Text("type") != "control_response") continue;
                    var envelope = doc.RootElement.Get("response");
                    if (envelope.Text("request_id") != requestId) continue;
                    if (envelope.Text("subtype") != "success") throw new IOException("Claude control request failed.");
                    var reply = envelope.Get("response");
                    if (reply.ValueKind != JsonValueKind.Object) throw new IOException("Missing Claude control response.");
                    return reply.Clone();
                }
                throw new IOException("Claude CLI closed its output.");
            }

            await Send(new { type = "control_request", request_id = "1", request = new { subtype = "initialize" } })
                .ConfigureAwait(false);
            var init = await ControlReply("1").ConfigureAwait(false);
            var supportsUsage = init.Get("capabilities").Items()
                .Any(item => item.ValueKind == JsonValueKind.String && item.GetString() == "get_usage_detached_v1");
            if (!supportsUsage) return new(null, null, DateTimeOffset.Now, QuotaState.UnsupportedCli);

            await Send(new { type = "control_request", request_id = "2", request = new { subtype = "get_usage", skip_behaviors = true } })
                .ConfigureAwait(false);
            var usage = await ControlReply("2").ConfigureAwait(false);
            return ClaudeQuota.ParseLive(usage, DateTimeOffset.Now);
        }
        finally
        {
            try { process.StandardInput.Close(); }
            catch (Exception e) when (e is IOException or InvalidOperationException or ObjectDisposedException) { }
            Stop(process);
            try { await stderr.ConfigureAwait(false); }
            catch (Exception e) when (e is IOException or OperationCanceledException) { }
            token.ThrowIfCancellationRequested();
        }
    }

    private static async Task<string> RunAsync(string executable, string[] arguments, CancellationToken token)
    {
        using var process = Start(executable, arguments, withInput: false);
        using var lifetime = token.Register(() => Stop(process));
        try
        {
            var output = process.StandardOutput.ReadToEndAsync(token);
            var error = process.StandardError.ReadToEndAsync(token);
            await Task.WhenAll(output, error, process.WaitForExitAsync(token)).ConfigureAwait(false);
            if (process.ExitCode != 0) throw new IOException("Provider command failed.");
            return await output.ConfigureAwait(false);
        }
        finally
        {
            Stop(process);
            token.ThrowIfCancellationRequested();
        }
    }

    private static Process Start(string cli, string[] args, bool withInput)
    {
        var start = new ProcessStartInfo(cli)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Path.GetTempPath(),
            RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = withInput,
            StandardOutputEncoding = System.Text.Encoding.UTF8
        };
        foreach (var key in args) start.ArgumentList.Add(key);
        return Process.Start(start) ?? throw new IOException("Provider command did not start.");
    }

    private static void Stop(Process process)
    {
        try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
        catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }
    }

    private static string? FindExecutable(Provider provider)
    {
        var command = provider switch
        {
            Provider.Codex => "codex.exe",
            Provider.Antigravity => "agy.exe",
            Provider.Claude => "claude.exe",
            _ => throw new ArgumentOutOfRangeException(nameof(provider))
        };
        var envKey = provider switch
        {
            Provider.Codex => "CODEX_EXE",
            Provider.Antigravity => "AGY_EXE",
            Provider.Claude => "CLAUDE_EXE",
            _ => throw new ArgumentOutOfRangeException(nameof(provider))
        };
        var configured = Environment.GetEnvironmentVariable(envKey);
        if (!string.IsNullOrEmpty(configured))
            return Path.IsPathFullyQualified(configured) && File.Exists(configured) ? configured : null;

        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var roaming = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var directories = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator)
            .Select(dir => dir.Trim().Trim('"')).Where(Path.IsPathFullyQualified).ToList();
        directories.Insert(0, Path.Combine(home, ".local", "bin"));
        if (provider == Provider.Antigravity) directories.Insert(0, Path.Combine(local, "agy", "bin"));
        if (provider == Provider.Claude)
        {
            directories.Insert(0, Path.Combine(local, "Programs", "claude-code"));
            directories.Insert(0, Path.Combine(home, ".claude", "local"));
        }
        var candidates = directories.Select(dir => Path.Combine(dir, command)).ToList();

        if (provider == Provider.Codex)
        {
            var arch = RuntimeInformation.OSArchitecture == Architecture.Arm64 ? "arm64" : "x64";
            var target = arch == "arm64" ? "aarch64-pc-windows-msvc" : "x86_64-pc-windows-msvc";
            foreach (var dir in directories.Prepend(Path.Combine(roaming, "npm")).Distinct(StringComparer.OrdinalIgnoreCase))
            {
                var modules = Path.Combine(dir, "node_modules", "@openai");
                candidates.Add(Path.Combine(modules, $"codex-win32-{arch}", "vendor", target, "bin", command));
                candidates.Add(Path.Combine(modules, "codex", "node_modules", "@openai",
                                            $"codex-win32-{arch}", "vendor", target, "bin", command));
                candidates.Add(Path.Combine(modules, "codex", "vendor", target, "bin", command));
            }
        }

        return candidates.FirstOrDefault(File.Exists);
    }
}
