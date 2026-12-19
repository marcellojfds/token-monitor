namespace TokenMonitor.Core;

public sealed record ProviderPaths(string Codex, string Gemini, string Claude, string Kimi, string Grok,
                                   string Qwen, string OpenCodeDatabase)
{
    public static ProviderPaths FromEnvironment()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var data = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var xdg = Location("XDG_DATA_HOME", Path.Combine(home, ".local", "share"));
        var openCodeHome = Path.Combine(xdg, "opencode");
        var database = Environment.GetEnvironmentVariable("OPENCODE_DB");
        if (string.IsNullOrWhiteSpace(database))
        {
            database = Path.Combine(openCodeHome, "opencode.db");
            var localDatabase = Path.Combine(data, "opencode", "opencode.db");
            if (!File.Exists(database) && !string.IsNullOrEmpty(data) && File.Exists(localDatabase))
                database = localDatabase;
        }
        else
        {
            database = database == ":memory:" ? "" : Path.GetFullPath(database, openCodeHome);
        }

        return new(Location("CODEX_HOME", Path.Combine(home, ".codex")), Path.Combine(home, ".gemini"),
                   ClaudeHome,
                   Location("KIMI_CODE_HOME", Path.Combine(home, ".kimi-code")),
                   Location("GROK_HOME", Path.Combine(home, ".grok")),
                   Location("QWEN_HOME", Path.Combine(home, ".qwen")), database);
    }

    public static string ClaudeHome => Location("CLAUDE_CONFIG_DIR",
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude"));

    public static string ClaudeStateFile =>
        Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") is { Length: > 0 }
            ? Path.Combine(ClaudeHome, ".claude.json")
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude.json");

    private static string Location(string variable, string fallback) =>
        Environment.GetEnvironmentVariable(variable) is { Length: > 0 } path ? Path.GetFullPath(path) : fallback;
}
