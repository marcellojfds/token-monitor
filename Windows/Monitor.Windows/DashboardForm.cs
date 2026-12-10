using TokenMonitor.Core;
using static TokenMonitor.Windows.UiText;

namespace TokenMonitor.Windows;

internal sealed class DashboardForm : Form
{
    private static readonly Color Ink = Color.FromArgb(233, 240, 248);
    private static readonly Color Muted = Color.FromArgb(168, 185, 204);
    private static readonly Color Background = Color.FromArgb(15, 26, 43);
    private static readonly Color Surface = Color.FromArgb(25, 42, 62);
    private static readonly Color Selected = Color.FromArgb(49, 79, 106);
    private static readonly Color Accent = Color.FromArgb(108, 233, 191);
    private static readonly Color Violet = Color.FromArgb(174, 186, 255);
    private static readonly Dictionary<(float, bool), Font> Fonts = [];

    private readonly FlowLayoutPanel cards = new()
    {
        Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true
    };
    private readonly Label status = Label("", 8, bold: false, Muted);
    private readonly CheckBox period = new() { Text = Tr("Last 7 days"), AutoSize = true, ForeColor = Ink };
    private readonly Button limits = Button("Limits");
    private readonly Button local = Button("Local tokens");
    private Preferences preferences = Preferences.Default();
    private Snapshot? snapshot;
    private IReadOnlyDictionary<Provider, QuotaReport> quotas = new Dictionary<Provider, QuotaReport>();
    private IReadOnlyDictionary<Provider, List<QuotaPoint>> history = new Dictionary<Provider, List<QuotaPoint>>();
    private string? expanded;
    private bool showingLocal;
    private bool busy;
    private bool failed;

    public DashboardForm(Action refresh, Action openSettings)
    {
        Text = Tr("Token Monitor");
        ShowInTaskbar = false;
        TopMost = true;
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.FixedToolWindow;
        StartPosition = FormStartPosition.Manual;
        ClientSize = new Size(436, 558);
        BackColor = Background;
        ForeColor = Ink;
        Font = new Font("Segoe UI", 9);
        KeyPreview = true;
        KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Hide(); };

        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(13), ColumnCount = 1, RowCount = 3 };
        layout.ColumnStyles.Add(new(SizeType.Percent, 100));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.Percent, 100));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        var heading = Stack(Background);
        var titleRow = new TableLayoutPanel { AutoSize = true, Dock = DockStyle.Top, ColumnCount = 2, Margin = Padding.Empty };
        titleRow.ColumnStyles.Add(new(SizeType.Percent, 100));
        titleRow.ColumnStyles.Add(new(SizeType.AutoSize));
        var title = Stack(Background);
        Row(title, Label(Tr("Token Monitor"), 17, true, Ink));
        Row(title, Label(Tr("AI usage and limits"), 9, false, Muted));
        titleRow.Controls.Add(title, 0, 0);
        var actions = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = Padding.Empty, Dock = DockStyle.Right };
        var refreshButton = Button("Refresh");
        var settingsButton = Button("Settings");
        refreshButton.Click += (_, _) => refresh();
        settingsButton.Click += (_, _) => openSettings();
        actions.Controls.Add(refreshButton);
        actions.Controls.Add(settingsButton);
        titleRow.Controls.Add(actions, 1, 0);
        Row(heading, titleRow);

        var tabs = new TableLayoutPanel { ColumnCount = 2, RowCount = 1, Height = 35, Dock = DockStyle.Top, Margin = new(0, 9, 0, 3) };
        tabs.ColumnStyles.Add(new(SizeType.Percent, 50));
        tabs.ColumnStyles.Add(new(SizeType.Percent, 50));
        limits.Dock = local.Dock = DockStyle.Fill;
        tabs.Controls.Add(limits, 0, 0);
        tabs.Controls.Add(local, 1, 0);
        limits.Click += (_, _) => SwitchTab(false);
        local.Click += (_, _) => SwitchTab(true);
        Row(heading, tabs);
        period.CheckedChanged += (_, _) => Render();
        Row(heading, period);
        layout.Controls.Add(heading, 0, 0);
        layout.Controls.Add(cards, 0, 1);
        layout.Controls.Add(status, 0, 2);
        Controls.Add(layout);
        cards.SizeChanged += (_, _) => ResizeCards();
        SwitchTab(false);
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            Hide();
        }
        base.OnFormClosing(e);
    }

    public void OpenNearTray()
    {
        var area = Screen.FromPoint(Cursor.Position).WorkingArea;
        Location = new Point(Math.Max(area.Left, area.Right - Width - 10), Math.Max(area.Top, area.Bottom - Height - 10));
        Show();
        Activate();
    }

    public void Present(Preferences options, Snapshot? data, IReadOnlyDictionary<Provider, QuotaReport> reports,
                        IReadOnlyDictionary<Provider, List<QuotaPoint>> liveHistory, bool refreshing, bool error)
    {
        preferences = options;
        snapshot = data;
        quotas = reports;
        history = liveHistory;
        busy = refreshing;
        failed = error;
        Render();
    }

    internal void SwitchTab(bool localTokens)
    {
        showingLocal = localTokens;
        local.BackColor = localTokens ? Selected : Surface;
        limits.BackColor = localTokens ? Surface : Selected;
        period.Visible = localTokens;
        Render();
    }

    internal void ExpandForPreview(Provider provider)
    {
        expanded = provider.ToString();
        Render();
    }

    private void Render()
    {
        var scroll = -cards.AutoScrollPosition.Y;
        cards.SuspendLayout();
        try
        {
            foreach (Control current in cards.Controls.Cast<Control>().ToArray()) current.Dispose();
            if (showingLocal) RenderLocal();
            else RenderLimits();
            ResizeCards();
            cards.AutoScrollPosition = new Point(0, scroll);
        }
        finally { cards.ResumeLayout(); }

        status.Text = failed ? Tr("Refresh failed. Try again.")
            : busy ? Tr(showingLocal ? "Reading session history…" : "Checking…")
            : snapshot is { } fresh ? F("Updated {0}", fresh.Updated.ToLocalTime().ToString("t")) : "";
    }

    private void ResizeCards()
    {
        var width = Math.Max(250, cards.ClientSize.Width - SystemInformation.VerticalScrollBarWidth - 6);
        foreach (Control item in cards.Controls)
            if (item.Width != width) item.Width = width;
    }

    private void RenderLimits()
    {
        var shown = preferences.Enabled.Where(provider => provider.HasQuota()).Order().ToArray();
        if (shown.Length == 0)
        {
            cards.Controls.Add(Label(Tr("Enable Codex or Antigravity in Settings to view account quotas."), 9, false, Muted));
            return;
        }

        foreach (var provider in shown)
        {
            var tint = Tint(provider);
            var card = Stack(Surface, new Padding(11));
            Row(card, Label(provider.Name(), 11, true, tint));
            if (quotas.TryGetValue(provider, out var report) && report.State == QuotaState.Available)
            {
                var columns = new TableLayoutPanel { AutoSize = true, Dock = DockStyle.Top, ColumnCount = 2, Margin = Padding.Empty };
                columns.ColumnStyles.Add(new(SizeType.Percent, 50));
                columns.ColumnStyles.Add(new(SizeType.Percent, 50));
                columns.Controls.Add(QuotaColumn("5 hours", report.FiveHours, tint), 0, 0);
                columns.Controls.Add(QuotaColumn("Week", report.Week, tint), 1, 0);
                Row(card, columns);
                Row(card, Label(F("Checked {0}", report.CheckedAt.ToLocalTime().ToString("t")), 8, false, Muted));
            }
            else
            {
                Row(card, Label(report is null && busy ? Tr("Checking…")
                    : QuotaStatus(report?.State ?? QuotaState.Unavailable), 9, false, Muted));
            }
            cards.Controls.Add(card);
        }
    }

    private static Control QuotaColumn(string title, QuotaWindow? window, Color tint)
    {
        var column = Stack(Surface, new Padding(0, 5, 8, 5));
        Row(column, Label(Tr(title), 9, false, Muted));
        Row(column, Label(window is null ? "—" : window.Remaining.ToString("P0"), 18, true, tint));
        Row(column, new QuotaMeter(window?.Remaining ?? 0, tint) { Height = 5, Margin = new Padding(3, 1, 3, 4) });
        Row(column, Label(window?.ResetsAt is { } reset ? F("Resets {0}", reset.ToLocalTime().ToString("g")) : "—", 8, false, Muted));
        return column;
    }

    private void RenderLocal()
    {
        foreach (var provider in preferences.Enabled.Order())
        {
            Usage? usage = null;
            snapshot?.Local.TryGetValue(provider, out usage);
            AddUsageCard(provider.ToString(), provider.Name(), usage, Tint(provider), provider);
        }

        foreach (var entry in preferences.Manual)
        {
            Usage? usage = null;
            snapshot?.Manual.TryGetValue(entry.Id, out usage);
            AddUsageCard(entry.Id.ToString(), entry.Name + " · " + Tr("Manual"), usage, Muted, null);
        }

        if (preferences.Enabled.Count == 0 && preferences.Manual.Count == 0)
            cards.Controls.Add(Label(Tr("Enable providers in Settings to view local usage."), 9, false, Muted));
    }

    private void AddUsageCard(string id, string name, Usage? usage, Color tint, Provider? provider)
    {
        var card = Stack(Surface, new Padding(10));
        var isExpanded = expanded == id;
        var heading = Button(name + (isExpanded ? "  ▾" : "  ›"), translate: false);
        heading.ForeColor = tint;
        heading.TextAlign = ContentAlignment.MiddleLeft;
        heading.Margin = Padding.Empty;
        heading.AccessibleName = name + " · " + Tr("Last 12 hours");
        heading.Click += (_, _) =>
        {
            expanded = isExpanded ? null : id;
            Render();
            if (expanded == id)
            {
                // Locate the newly created card after rebuilding the list.
                var item = cards.Controls.Cast<Control>().FirstOrDefault(control => Equals(control.Tag, id));
                if (item is not null) cards.ScrollControlIntoView(item);
            }
        };
        card.Tag = id;
        Row(card, heading);
        if (usage is not null)
        {
            var count = period.Checked ? usage.Week : usage.Today;
            Row(card, Label(count.Total.ToString("N0") + " " + Tr("Tokens").ToLowerInvariant(), 16, true, Ink));
            if (count.Total == 0) Row(card, Label(Tr("No usage recorded in this period."), 8, false, Muted));
            else if (provider.HasValue) Row(card, Label(SplitCounts(count), 8, false, Muted));
            if (usage.Unreadable > 0) Row(card, Label(Tr("Some session files could not be read."), 8, false, Muted));
            if (isExpanded && snapshot is { } data)
            {
                Row(card, Label(Tr("Last 12 hours"), 10, true, Ink));
                if (usage.RecentHours.Any(hour => hour.Total > 0))
                    Row(card, new UsageChart(usage.RecentHours, data.Updated, tint, provider.HasValue, Ink, Muted, Surface));
                else Row(card, Label(Tr("No usage recorded in the last 12 hours."), 8, false, Muted));
                if (provider is { } source && source.HasQuota())
                {
                    Row(card, Label(Tr("Quota used"), 9, true, Ink));
                    var live = history.TryGetValue(source, out var readings) ? readings : [];
                    var points = usage.QuotaHistory.Concat(live).Distinct().OrderBy(point => point.ObservedAt).ToArray();
                    if (points.Length == 0) Row(card, Label(Tr("No quota history yet."), 8, false, Muted));
                    else Row(card, new QuotaChart(points, data.Updated, tint, Violet, Ink, Muted, Surface));
                }
            }
        }
        else Row(card, Label(Tr("Reading session history…"), 8, false, Muted));
        cards.Controls.Add(card);
    }

    internal static string SplitCounts(Tokens counts) =>
        $"{Tr("Input")} {counts.Input:N0}   ·   {Tr("Cache")} {counts.Cached:N0}   ·   {Tr("Output")} {counts.Output:N0}";

    private static Color Tint(Provider provider) => provider switch
    {
        Provider.Codex => Accent,
        Provider.Antigravity => Violet,
        Provider.Claude => Color.FromArgb(246, 174, 127),
        Provider.Kimi => Color.FromArgb(225, 167, 231),
        Provider.Grok => Color.FromArgb(183, 169, 246),
        Provider.OpenCode => Color.FromArgb(105, 218, 225),
        _ => Color.FromArgb(195, 174, 250)
    };

    internal static Button Button(string title, bool translate = true) => new()
    {
        Text = translate ? Tr(title) : title,
        AutoSize = true,
        FlatStyle = FlatStyle.Flat, BackColor = Surface, ForeColor = Ink,
        Margin = new Padding(2)
    };

    private static Label Label(string text, float size, bool bold, Color color)
    {
        if (!Fonts.TryGetValue((size, bold), out var font))
            Fonts[(size, bold)] = font = new Font("Segoe UI", size, bold ? FontStyle.Bold : FontStyle.Regular);
        return new Label { Text = text, AutoSize = true, ForeColor = color, Font = font };
    }

    private static TableLayoutPanel Stack(Color color, Padding padding = default) => new()
    {
        ColumnCount = 1, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
        BackColor = color, Padding = padding, Margin = new Padding(0, 3, 0, 6),
        Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Top
    };

    private static void Row(TableLayoutPanel panel, Control control)
    {
        var index = panel.RowCount++;
        panel.RowStyles.Add(new(SizeType.AutoSize));
        control.Dock = DockStyle.Top;
        panel.Controls.Add(control, 0, index);
    }

    private sealed class QuotaMeter(double quota, Color color) : Control
    {
        protected override void OnPaint(PaintEventArgs e)
        {
            using var track = new SolidBrush(Selected);
            using var fill = new SolidBrush(color);
            e.Graphics.FillRectangle(track, ClientRectangle);
            e.Graphics.FillRectangle(fill, 0, 0, (float)(Width * quota), Height);
        }
    }
}
