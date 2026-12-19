using System.Diagnostics;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.Win32;
using TokenMonitor.Core;
using static TokenMonitor.Windows.UiText;

namespace TokenMonitor.Windows;

internal static partial class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        if (args is ["--claude-statusline"])
        {
            try
            {
                var status = ClaudeQuota.Capture(Console.In.ReadToEnd(), ProviderPaths.ClaudeHome, DateTimeOffset.Now);
                if (status is not null) Console.WriteLine(status);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or ArgumentException) { }
            return;
        }
        ApplicationConfiguration.Initialize();
        if (args is ["--smoke-test", var image])
        {
            RenderSmokeTest(image);
            return;
        }

        using var instance = new Mutex(true, @"Local\TokenMonitor", out var owner);
        if (!owner) return;
        using var context = new TrayContext();
        Application.Run(context);
    }

    private static void RenderSmokeTest(string image)
    {
        var now = DateTimeOffset.Now;
        var preferences = Preferences.Default();
        static Tokens Counts(long total) => Tokens.Measured(total * 89 / 100, total * 67 / 100, total - total * 89 / 100);
        var usage = new Usage();
        long[] recent = [0, 0, 180000, 0, 610000, 370000, 2200000, 1280000, 580000, 3950000, 2350000, 1170000];
        long[] days = [5050000, 14900000, 8790000, 6300000, 16000000, 7120000, 12690000];
        for (var i = 0; i < recent.Length; i++) usage.RecentHours[i] = Counts(recent[i]);
        for (var i = 0; i < days.Length; i++) usage.Days[i] = Counts(days[i]);
        for (var i = 0; i <= 8; i++)
        {
            var observation = now.AddMinutes((i - 8) * 78);
            usage.QuotaHistory.Add(new(QuotaInterval.FiveHours, observation, 0.10 + 0.06 * i, now.AddHours(2)));
            usage.QuotaHistory.Add(new(QuotaInterval.Week, observation, 0.06 + 0.01 * i, now.AddDays(4)));
        }
        var agy = new Usage();
        agy.Days[^1] = Counts(1580000);
        var snapshot = new Snapshot(now, new Dictionary<Provider, Usage> { [Provider.Codex] = usage, [Provider.Antigravity] = agy },
                                    new Dictionary<Guid, Usage>());
        var quotas = new Dictionary<Provider, QuotaReport>
        {
            [Provider.Codex] = new(new QuotaWindow(0.42, now.AddHours(2)), new QuotaWindow(0.86, now.AddDays(4)), now, QuotaState.Available),
            [Provider.Antigravity] = new(new QuotaWindow(0.91, now.AddHours(4)), new QuotaWindow(0.68, now.AddDays(5)), now, QuotaState.Available)
        };
        var liveHistory = new Dictionary<Provider, List<QuotaPoint>>();
        using var dashboard = new DashboardForm(() => { }, () => { });
        dashboard.Present(preferences, snapshot, quotas, liveHistory, false, false);
        dashboard.Show();
        CaptureDashboard(dashboard, Path.ChangeExtension(image, "limits.png"));
        dashboard.SwitchTab(true);
        dashboard.ExpandForPreview(Provider.Codex);
        CaptureDashboard(dashboard, image);
        var fixture = Path.Combine(Path.GetTempPath(), "token-monitor-activation-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(fixture);
        try
        {
            var store = new PreferencesStore(Path.Combine(fixture, "settings.json"));
            store.Save(preferences);
            using var settings = new SettingsForm(preferences, (provider, enabled) =>
            {
                var next = store.Load();
                if (enabled) next.Enabled.Add(provider);
                else next.Enabled.Remove(provider);
                store.Save(next);
                dashboard.Present(next, snapshot, quotas, liveHistory, true, false);
                if (enabled) dashboard.ShowOnHome(provider);
                return true;
            });
            settings.CreateControl();
            if (!settings.Result.Enabled.SetEquals(preferences.Enabled))
                throw new InvalidOperationException("Settings did not preserve the selected providers.");
            if (dashboard.Controls.Find("provider-Claude", true).Length != 0)
                throw new InvalidOperationException("The dashboard showed a disabled provider.");

            var sources = (CheckedListBox)settings.Controls.Find("local-providers", true).Single();
            var claude = sources.Items.IndexOf(Provider.Claude.Name());
            sources.SetItemChecked(claude, true);
            var enabled = store.Load();
            if (!enabled.Enabled.Contains(Provider.Claude) || dashboard.Controls.Find("provider-Claude", true).Length != 1)
                throw new InvalidOperationException("Enabling Claude did not immediately show its card on the main panel.");

            var projects = Directory.CreateDirectory(Path.Combine(fixture, "claude", "projects"));
            var transcript = JsonSerializer.Serialize(new
            {
                type = "assistant",
                timestamp = now,
                message = new { id = "example", usage = new { input_tokens = 32, output_tokens = 10 } }
            });
            File.WriteAllText(Path.Combine(projects.FullName, "session.jsonl"), transcript);
            var paths = new ProviderPaths(fixture, fixture, projects.Parent!.FullName, fixture, fixture, fixture, Path.Combine(fixture, "unused.db"));
            var claudeSnapshot = new UsageReader(paths).Read(new Preferences([Provider.Claude], []), now);
            dashboard.Present(enabled, claudeSnapshot, quotas, liveHistory, false, false);
            var card = dashboard.Controls.Find("provider-Claude", true).Single();
            if (card.Controls.Find("token-total", true).Single().Text != 42.ToString("N0"))
                throw new InvalidOperationException("The main panel did not show the tokens read from the Claude session.");

            quotas[Provider.Claude] = ExerciseClaudeStatusCommand(Path.Combine(fixture, "claude"), now);
            foreach (var local in new[] { false, true })
            {
                dashboard.SwitchTab(local);
                dashboard.Present(enabled, claudeSnapshot, quotas, liveHistory, false, false);
                var windows = dashboard.Controls.Find("provider-Claude", true).Single()
                    .Controls.Find("quota-windows", true).Single();
                var percentages = windows.Controls.Cast<Control>()
                    .SelectMany(column => column.Controls.OfType<Label>()).Select(label => label.Text).ToArray();
                if (!percentages.Contains("68%") || !percentages.Contains("32%"))
                    throw new InvalidOperationException("Both tabs must show the two Claude quotas.");
            }

            sources.SetItemChecked(claude, false);
            if (store.Load().Enabled.Contains(Provider.Claude) || dashboard.Controls.Find("provider-Claude", true).Length != 0)
                throw new InvalidOperationException("Disabling Claude did not remove its card from the main panel.");
        }
        finally { Directory.Delete(fixture, recursive: true); }
    }

    private static QuotaReport ExerciseClaudeStatusCommand(string home, DateTimeOffset now)
    {
        var executable = Environment.ProcessPath ?? throw new InvalidOperationException("Missing application path.");
        if (!ClaudeQuota.Connect(home, executable))
            throw new InvalidOperationException("The setup did not install a status line for a clean profile.");

        var settings = Path.Combine(home, "settings.json");
        using var json = JsonDocument.Parse(File.ReadAllText(settings));
        var command = json.RootElement.GetProperty("statusLine").GetProperty("command").GetString()!.Split(' ');
        var start = new ProcessStartInfo(command[0])
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true
        };
        start.Environment["CLAUDE_CONFIG_DIR"] = home;
        foreach (var argument in command.Skip(1)) start.ArgumentList.Add(argument);
        using var child = Process.Start(start) ?? throw new InvalidOperationException("The Claude status command did not launch.");
        var stdout = child.StandardOutput.ReadToEndAsync();
        var stderr = child.StandardError.ReadToEndAsync();
        child.StandardInput.Write(JsonSerializer.Serialize(new
        {
            session_id = "private-session",
            rate_limits = new
            {
                five_hour = new { used_percentage = 32, resets_at = now.AddHours(1).ToUnixTimeSeconds() },
                seven_day = new { used_percentage = 68, resets_at = now.AddDays(2).ToUnixTimeSeconds() }
            }
        }));
        child.StandardInput.Close();
        if (!child.WaitForExit(12000))
        {
            child.Kill(entireProcessTree: true);
            throw new InvalidOperationException("The Claude status command timed out.");
        }
        if (child.ExitCode != 0 || !stdout.GetAwaiter().GetResult().Contains("5h", StringComparison.Ordinal))
            throw new InvalidOperationException("The Claude status command did not write quota output. " + stderr.GetAwaiter().GetResult());

        var usage = ClaudeQuota.Read(home, now);
        var later = now.AddHours(2);
        var expired = ClaudeQuota.Read(home, later);
        if (usage.State != QuotaState.Available || expired.FiveHours?.IsHistorical(later) != true ||
            expired.FiveHours.ResetsAt >= later || expired.Week?.ResetsAt <= later ||
            File.ReadAllText(Path.Combine(home, "token-monitor-quota.json")).Contains("private-session", StringComparison.Ordinal))
            throw new InvalidOperationException("The quota cache must preserve valid windows only and exclude session data.");

        const string custom = """{"statusLine":{"type":"command","command":"existing"},"theme":"dark"}""";
        File.WriteAllText(settings, custom);
        if (ClaudeQuota.Connect(home, executable) || File.ReadAllText(settings) != custom)
            throw new InvalidOperationException("The setup must preserve an existing Claude status line.");
        return usage;
    }

    private static void CaptureDashboard(DashboardForm form, string image)
    {
        Application.DoEvents();
        form.Refresh();
        using var bitmap = new Bitmap(form.Width, form.Height);
        form.DrawToBitmap(bitmap, new Rectangle(0, 0, bitmap.Width, bitmap.Height));
        bitmap.Save(image, System.Drawing.Imaging.ImageFormat.Png);
        VerifyDashboardPixels(bitmap);
    }

    private static void VerifyDashboardPixels(Bitmap image)
    {
        // The Codex card and chart use mint green. A window containing only the
        // background and title bar can otherwise produce a valid, blank PNG.
        for (var y = 32; y < image.Height - 10; y += 2)
        for (var x = 8; x < image.Width - 8; x += 2)
        {
            var color = image.GetPixel(x, y);
            if (color is { G: >= 212, R: < 135, B: > 145 and < 216 }) return;
        }
        throw new InvalidOperationException("The dashboard did not render the Codex card.");
    }

    internal static Icon TrayIcon()
    {
        using var icon = new Bitmap(32, 32);
        using (var graphics = Graphics.FromImage(icon))
        {
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            graphics.Clear(Color.Transparent);
            using var tile = new SolidBrush(Color.FromArgb(20, 34, 53));
            using var ink = new SolidBrush(Color.FromArgb(108, 233, 191));
            graphics.FillEllipse(tile, 0, 0, 32, 32);
            graphics.FillRectangle(ink, 7, 16, 4, 8);
            graphics.FillRectangle(ink, 14, 11, 4, 13);
            graphics.FillRectangle(ink, 21, 6, 4, 18);
            graphics.FillRectangle(ink, 7, 26, 18, 1);
        }
        var handle = icon.GetHicon();
        try
        {
            using var wrapper = Icon.FromHandle(handle);
            return (Icon)wrapper.Clone();
        }
        finally { DestroyIcon(handle); }
    }

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool DestroyIcon(IntPtr handle);
}

internal sealed class TrayContext : ApplicationContext
{
    private const string StartupKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string StartupValue = "TokenMonitor";
    private readonly CancellationTokenSource lifetime = new();
    private readonly PreferencesStore store = new(Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TokenMonitor", "settings.json"));
    private readonly UsageReader reader = new(ProviderPaths.FromEnvironment());
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 60_000 };
    private readonly Icon icon = Program.TrayIcon();
    private readonly NotifyIcon tray;
    private readonly DashboardForm panel;
    private readonly ContextMenuStrip menu = new();
    private Preferences preferences;
    private Snapshot? snapshot;
    private readonly Dictionary<Provider, QuotaReport> quotas = [];
    private readonly Dictionary<Provider, List<QuotaPoint>> history = [];
    private readonly Dictionary<Provider, DateTimeOffset> quotaAttempts = [];
    private readonly HashSet<Provider> quotasInFlight = [];
    private bool refreshing;
    private bool refreshAgain;
    private bool failed;
    private bool settingsOpen;
    private int revision;

    public TrayContext()
    {
        preferences = store.Load();
        panel = new DashboardForm(() => _ = RefreshAsync(force: true), ShowSettings) { Icon = icon };
        var open = new ToolStripMenuItem(Tr("Open Token Monitor"), null, (_, _) => OpenPanel());
        var refresh = new ToolStripMenuItem(Tr("Refresh"), null, async (_, _) => await RefreshAsync(force: true));
        var settings = new ToolStripMenuItem(Tr("Settings"), null, (_, _) => ShowSettings());
        var startup = new ToolStripMenuItem(Tr("Launch at sign-in")) { Checked = StartupEnabled() };
        startup.Click += (_, _) => SetStartup(startup);
        menu.Items.AddRange([open, refresh, settings, startup, new ToolStripSeparator(),
                             new ToolStripMenuItem(Tr("Quit"), null, (_, _) => ExitThread())]);
        tray = new NotifyIcon { Icon = icon, Text = Tr("Token Monitor"), Visible = true, ContextMenuStrip = menu };
        tray.MouseClick += (_, e) =>
        {
            if (e.Button == MouseButtons.Left)
            {
                if (panel.Visible) panel.Hide();
                else OpenPanel();
            }
        };
        Present();
        timer.Tick += async (_, _) => await RefreshAsync(force: false);
        timer.Start();
        Application.Idle += FirstRefresh;
    }

    private async void FirstRefresh(object? sender, EventArgs e)
    {
        Application.Idle -= FirstRefresh;
        await RefreshAsync(force: false);
    }

    private void OpenPanel()
    {
        if (settingsOpen) return;
        panel.OpenNearTray();
        if (snapshot is null || DateTimeOffset.Now - snapshot.Updated > TimeSpan.FromMinutes(1))
            _ = RefreshAsync(force: false);
    }

    private void ShowSettings()
    {
        if (settingsOpen) return;
        panel.Hide();
        settingsOpen = true;
        try
        {
            using var settings = new SettingsForm(preferences, SetProviderEnabled) { Icon = icon };
            if (settings.ShowDialog() != DialogResult.OK) return;
            SavePreferences(settings.Result);
        }
        finally
        {
            settingsOpen = false;
            OpenPanel();
        }
    }

    private bool SetProviderEnabled(Provider provider, bool enabled)
    {
        var next = preferences.Copy();
        var changed = enabled ? next.Enabled.Add(provider) : next.Enabled.Remove(provider);
        return !changed || SavePreferences(next, enabled ? provider : null);
    }

    private bool SavePreferences(Preferences next, Provider? recentlyEnabled = null)
    {
        try { store.Save(next); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            MessageBox.Show(Tr("Could not save settings."), Tr("Token Monitor"));
            return false;
        }
        preferences = next;
        revision++;
        foreach (var provider in Enum.GetValues<Provider>().Where(provider => !next.Enabled.Contains(provider)))
        {
            quotas.Remove(provider);
            history.Remove(provider);
            quotaAttempts.Remove(provider);
        }
        Present();
        if (recentlyEnabled is { } providerToShow) panel.ShowOnHome(providerToShow);
        if (refreshing) refreshAgain = true;
        else _ = RefreshAsync(force: false);
        return true;
    }

    private async Task RefreshAsync(bool force)
    {
        if (lifetime.IsCancellationRequested) return;
        _ = RefreshQuotasAsync(force, lifetime.Token);
        if (refreshing)
        {
            refreshAgain |= force;
            return;
        }

        refreshing = true;
        failed = false;
        var current = revision;
        var options = preferences.Copy();
        var now = DateTimeOffset.Now;
        var token = lifetime.Token;
        Present();
        try
        {
            var local = await Task.Run(() => reader.Read(options, now), token);
            if (!token.IsCancellationRequested && current == revision) snapshot = local;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
        {
            failed = true;
        }
        finally
        {
            refreshing = false;
            if (!token.IsCancellationRequested)
            {
                Present();
                if (refreshAgain)
                {
                    refreshAgain = false;
                    _ = RefreshAsync(force: true);
                }
            }
        }
    }

    private Task RefreshQuotasAsync(bool force, CancellationToken token)
    {
        var now = DateTimeOffset.Now;
        return Task.WhenAll(preferences.Enabled.Where(provider => provider.HasQuota() &&
            !quotasInFlight.Contains(provider) &&
            (force || !quotaAttempts.TryGetValue(provider, out var last) || now - last >= TimeSpan.FromMinutes(2))))
            .ToArray().Select(ReadQuotaAsync));

        async Task ReadQuotaAsync(Provider provider)
        {
            quotasInFlight.Add(provider);
            quotaAttempts[provider] = now;
            try
            {
                var report = await QuotaClient.ReadAsync(provider, token);
                if (token.IsCancellationRequested || !preferences.Enabled.Contains(provider)) return;
                quotas[provider] = report;
                if (!history.TryGetValue(provider, out var points)) history[provider] = points = [];
                points.RemoveAll(point => point.ObservedAt < now.AddHours(-Usage.Hours));
                points.AddRange(report.Points().Where(point => point.ObservedAt >= now.AddHours(-Usage.Hours) &&
                    !points.Contains(point)).ToArray());
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { }
            catch (ArgumentException)
            {
                if (preferences.Enabled.Contains(provider))
                    quotas[provider] = new(null, null, now, QuotaState.Unavailable);
            }
            finally
            {
                quotasInFlight.Remove(provider);
                if (!token.IsCancellationRequested) Present();
            }
        }
    }

    private void Present() => panel.Present(preferences, snapshot, quotas, history, refreshing, failed);

    private static bool StartupEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(StartupKey);
            return key?.GetValue(StartupValue) as string == StartupCommand();
        }
        catch (Exception e) when (e is UnauthorizedAccessException or System.Security.SecurityException or IOException) { return false; }
    }

    private static string StartupCommand() => "\"" + Environment.ProcessPath + "\"";

    private static void SetStartup(ToolStripMenuItem item)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(StartupKey);
            if (item.Checked) key.DeleteValue(StartupValue, throwOnMissingValue: false);
            else key.SetValue(StartupValue, StartupCommand());
            item.Checked = !item.Checked;
        }
        catch (Exception e) when (e is UnauthorizedAccessException or System.Security.SecurityException or IOException)
        {
            MessageBox.Show(Tr("Could not change sign-in startup."), Tr("Token Monitor"));
        }
    }

    protected override void ExitThreadCore()
    {
        lifetime.Cancel();
        timer.Stop();
        tray.Visible = false;
        base.ExitThreadCore();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            lifetime.Cancel();
            Application.Idle -= FirstRefresh;
            timer.Dispose();
            tray.Dispose();
            panel.Dispose();
            menu.Dispose();
            icon.Dispose();
            lifetime.Dispose();
        }
        base.Dispose(disposing);
    }
}
