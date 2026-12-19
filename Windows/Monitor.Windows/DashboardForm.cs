using System.Drawing.Drawing2D;
using TokenMonitor.Core;
using static TokenMonitor.Windows.DashboardChrome;
using static TokenMonitor.Windows.UiText;

namespace TokenMonitor.Windows;

internal sealed class DashboardForm : Form
{
    private static readonly Color CardBase = Color.FromArgb(34, 72, 100);
    private static readonly Color ChartFill = Color.FromArgb(33, 66, 92);
    private static readonly Dictionary<(float, bool), Font> Fonts = [];

    private readonly DashboardViewport viewport = new();
    private FlowLayoutPanel Cards => viewport.Items;
    private readonly Label status = Label("", 7.5f, false, Muted);
    private readonly Label subtitle = Label("", 8.5f, false, Muted);
    private readonly DashboardButton limits = Button(Tr("Limits"));
    private readonly DashboardButton local = Button(Tr("Local tokens"));
    private readonly DashboardButton today = Button(Tr("Today"));
    private readonly DashboardButton week = Button(Tr("Last 7 days"));
    private readonly TableLayoutPanel period;
    private readonly TableLayoutPanel layout;
    private readonly DashboardButton refreshButton;
    private readonly ToolTip hints = new();
    private Preferences preferences = Preferences.Default();
    private Snapshot? snapshot;
    private IReadOnlyDictionary<Provider, QuotaReport> quotas = new Dictionary<Provider, QuotaReport>();
    private IReadOnlyDictionary<Provider, List<QuotaPoint>> history = new Dictionary<Provider, List<QuotaPoint>>();
    private string? expanded;
    private Provider? recentlyEnabled;
    private bool showingLocal;
    private bool showingWeek;
    private bool busy;
    private bool failed;
    private bool openByTray;
    private bool sizing;

    public DashboardForm(Action refresh, Action openSettings)
    {
        Text = Tr("Token Monitor");
        ShowInTaskbar = false;
        TopMost = true;
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.Manual;
        ClientSize = new Size(347, 405);
        BackColor = Background;
        ForeColor = Ink;
        Font = Typography(9, false);
        DoubleBuffered = true;
        ResizeRedraw = true;
        KeyPreview = true;
        KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Hide(); };

        layout = Stack(padding: new Padding(13, 11, 13, 10));
        layout.AutoSize = false;
        layout.Dock = DockStyle.Fill;
        layout.RowCount = 3;
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.Percent, 100));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        var heading = Stack();
        var titleRow = Columns(SizeType.Percent, 100, SizeType.AutoSize, 0);
        var title = Stack();
        Row(title, Label(Tr("Token Monitor"), 13, true, Ink));
        Row(title, subtitle);
        titleRow.Controls.Add(title, 0, 0);
        var actions = new FlowLayoutPanel
        {
            AutoSize = true, WrapContents = false, Margin = new Padding(0, 1, 0, 0),
            Dock = DockStyle.Right, BackColor = Color.Transparent
        };
        refreshButton = IconButton("\uE72C", Tr("Refresh"));
        var settings = IconButton("\uE713", Tr("Settings"));
        refreshButton.Click += (_, _) => refresh();
        settings.Click += (_, _) => openSettings();
        hints.SetToolTip(refreshButton, Tr("Refresh"));
        hints.SetToolTip(settings, Tr("Settings"));
        actions.Controls.AddRange([refreshButton, settings]);
        titleRow.Controls.Add(actions, 1, 0);
        Row(heading, titleRow);

        var tabs = Segments(limits, local);
        tabs.Margin = new Padding(0, 9, 0, 8);
        limits.Click += (_, _) => SwitchTab(false);
        local.Click += (_, _) => SwitchTab(true);
        Row(heading, tabs);
        period = Columns(SizeType.Percent, 100, SizeType.Absolute, 179);
        period.Margin = new Padding(0, 0, 0, 6);
        var periodLabel = Label(Tr("Period"), 8, false, Muted);
        periodLabel.Anchor = AnchorStyles.Left;
        period.Controls.Add(periodLabel, 0, 0);
        var periods = Segments(today, week);
        periods.Margin = Padding.Empty;
        today.Selected = true;
        today.Click += (_, _) => SwitchPeriod(false);
        week.Click += (_, _) => SwitchPeriod(true);
        period.Controls.Add(periods, 1, 0);
        Row(heading, period);

        var footer = Columns(SizeType.Percent, 54, SizeType.Percent, 46);
        footer.Margin = new Padding(0, 6, 0, 0);
        var hideHint = Label(Tr("Click tray icon to close"), 7.5f, false, Muted);
        status.Anchor = AnchorStyles.Left;
        hideHint.Anchor = AnchorStyles.Right;
        footer.Controls.Add(status, 0, 0);
        footer.Controls.Add(hideHint, 1, 0);
        layout.Controls.Add(heading, 0, 0);
        layout.Controls.Add(viewport, 0, 1);
        layout.Controls.Add(footer, 0, 2);
        Controls.Add(layout);
        SizeChanged += (_, _) => ApplyCorners();
        MouseWheel += (_, e) =>
        {
            if (viewport.ClientRectangle.Contains(viewport.PointToClient(Cursor.Position)))
                viewport.ScrollWheel(e.Delta);
        };
        ApplyCorners();
        SwitchTab(false);
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        if (ClientSize.Width == 0 || ClientSize.Height == 0) return;
        using var gradient = new LinearGradientBrush(ClientRectangle, LightBackground, Background, 112f);
        e.Graphics.FillRectangle(gradient, ClientRectangle);
        using var border = new Pen(Color.FromArgb(142, 137, 180, 206));
        using var outline = Rounded(new RectangleF(0.5f, 0.5f, Width - 1, Height - 1), Radius);
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        e.Graphics.DrawPath(border, outline);
    }

    private float Radius => 15f * DeviceDpi / 96f;

    private void ApplyCorners()
    {
        if (Width <= 0 || Height <= 0) return;
        using var outline = Rounded(ClientRectangle, Radius);
        var old = Region;
        Region = new Region(outline);
        old?.Dispose();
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

    protected override void Dispose(bool disposing)
    {
        if (disposing) hints.Dispose();
        base.Dispose(disposing);
    }

    public void OpenNearTray()
    {
        openByTray = true;
        var area = Screen.FromPoint(Cursor.Position).WorkingArea;
        FitHeight(area.Height);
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
        local.Selected = localTokens;
        limits.Selected = !localTokens;
        local.Invalidate();
        limits.Invalidate();
        period.Visible = localTokens;
        Render();
    }

    internal void ShowOnHome(Provider provider)
    {
        recentlyEnabled = provider;
        viewport.Offset = 0;
        SwitchTab(false);
    }

    private void SwitchPeriod(bool lastWeek)
    {
        showingWeek = lastWeek;
        today.Selected = !lastWeek;
        week.Selected = lastWeek;
        today.Invalidate();
        week.Invalidate();
        Render();
    }

    internal void ExpandForPreview(Provider provider)
    {
        expanded = provider.ToString();
        Render();
    }

    private void Render()
    {
        var homeSources = preferences.Enabled.Where(provider => !provider.HasQuota() || provider == Provider.Claude)
            .OrderBy(provider => provider != recentlyEnabled).ThenBy(provider => provider).ToArray();
        var showsHomeUsage = homeSources.Length > 0 || preferences.Manual.Count > 0;
        subtitle.Text = Tr(showingLocal ? "Local sessions on this PC" :
                          showsHomeUsage ? "Account limits and local usage" : "Remaining quota and next reset");
        var scroll = viewport.Offset;
        Cards.SuspendLayout();
        try
        {
            foreach (Control current in Cards.Controls.Cast<Control>().ToArray()) current.Dispose();
            if (showingLocal)
                RenderLocal(preferences.Enabled.Order());
            else
            {
                if (showsHomeUsage)
                {
                    Cards.Controls.Add(Label(Tr("Local usage today"), 8.5f, true, Muted, new Padding(0, 0, 0, 5)));
                    RenderLocal(homeSources);
                }
                RenderLimits(showsHomeUsage);
            }
        }
        finally { Cards.ResumeLayout(); }

        viewport.Reflow();
        refreshButton.Enabled = !busy;
        status.Text = failed ? Tr("Refresh failed. Try again.")
            : !showingLocal && !showsHomeUsage ? "" : busy ? Tr("Reading session history…")
            : snapshot is { } fresh ? F("Updated {0}", fresh.Updated.ToLocalTime().ToString("t")) : "";
        FitHeight(Screen.FromControl(this).WorkingArea.Height);
        viewport.Offset = scroll;
    }

    private void FitHeight(int available)
    {
        if (sizing) return;
        sizing = true;
        try
        {
            var scale = DeviceDpi / 96f;
            var width = Math.Max(235, viewport.ClientSize.Width);
            var content = viewport.ContentHeight;
            var outer = layout.Padding.Vertical + layout.Controls[0].GetPreferredSize(new Size(width, 0)).Height + (int)(27 * scale);
            var maximum = Math.Max((int)(166 * scale), Math.Min((int)(586 * scale), available - (int)(28 * scale)));
            var next = Math.Clamp(content + outer, (int)(166 * scale), maximum);
            if (Height == next) return;
            var bottom = Bottom;
            ClientSize = new Size(ClientSize.Width, next);
            if (Visible && openByTray) Top = Math.Max(Screen.FromControl(this).WorkingArea.Top, bottom - Height);
        }
        finally { sizing = false; }
    }

    private void RenderLimits(bool showsHomeUsage)
    {
        var shown = preferences.Enabled.Where(provider => provider.HasQuota() && provider != Provider.Claude).Order().ToArray();
        if (shown.Length == 0)
        {
            if (!showsHomeUsage)
                Cards.Controls.Add(Label(Tr("Enable providers in Settings to view local usage."), 8, false, Muted));
            return;
        }

        foreach (var provider in shown)
        {
            var tint = Tint(provider);
            var card = Card(tint);
            Row(card, ProviderTitle(provider.Name(), Symbol(provider), tint));
            AddQuotaRows(card, provider, tint);
            Cards.Controls.Add(card);
        }
    }

    private void AddQuotaRows(TableLayoutPanel card, Provider provider, Color tint)
    {
        quotas.TryGetValue(provider, out var report);
        var columns = Columns(SizeType.Percent, 50, SizeType.Percent, 50);
        columns.Name = "quota-windows";
        columns.Margin = new Padding(0, 4, 0, 2);
        columns.Controls.Add(QuotaColumn("5 hours", report?.FiveHours, tint), 0, 0);
        columns.Controls.Add(QuotaColumn("Week", report?.Week, tint), 1, 0);
        Row(card, columns);
        var isCached = report is { FiveHours.ObservedAt: not null } or { Week.ObservedAt: not null };
        var label = report?.State == QuotaState.Available
            ? F(provider == Provider.Claude && isCached ? "Last Claude Code reading: {0}" : "Checked {0}",
                report.CheckedAt.ToLocalTime().ToString(
                    provider == Provider.Claude && isCached && report.CheckedAt.LocalDateTime.Date != DateTime.Today ? "g" : "t"))
            : report is null && busy ? Tr("Checking…") : QuotaStatus(provider, report?.State ?? QuotaState.Unavailable);
        Row(card, Label(label, 7.8f, false, Muted));
    }

    private static Control QuotaColumn(string title, QuotaWindow? window, Color tint)
    {
        var column = Stack(padding: new Padding(0, 2, 11, 3));
        Row(column, Label(Tr(title), 8, true, Muted));
        var historical = window?.IsHistorical(DateTimeOffset.Now) == true;
        var accent = historical ? Muted : tint;
        var amount = window is null ? "—" : (window.Remaining * 100).ToString("0.#") + "%";
        Row(column, Label(amount, 17, true, window is null ? Muted : accent));
        Row(column, new QuotaMeter(window?.Remaining ?? 0, accent) { Height = 4, Margin = new Padding(0, 2, 0, 4) });
        var reset = window?.ResetsAt?.ToLocalTime();
        var resetText = reset is null ? "—" : historical && reset <= DateTimeOffset.Now
            ? Tr("Waiting for a new reading") : reset.Value.Date == DateTime.Now.Date
            ? F("Resets today at {0}", reset.Value.ToString("t"))
            : F("Resets {0}", reset.Value.ToString("g"));
        Row(column, Label(resetText, 7.4f, false, Muted));
        if (historical) Row(column, Label(Tr("Previous reading"), 7.4f, true, Muted));
        return column;
    }

    private void RenderLocal(IEnumerable<Provider> sources)
    {
        foreach (var provider in sources)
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
            Cards.Controls.Add(Label(Tr("Enable providers in Settings to view local usage."), 8, false, Muted));
    }

    private void AddUsageCard(string id, string name, Usage? usage, Color tint, Provider? provider)
    {
        var group = Stack();
        group.Tag = id;
        group.Name = "provider-" + id;
        group.Margin = new Padding(0, 0, 0, 7);
        var summary = Card(tint);
        summary.Margin = Padding.Empty;
        var isExpanded = expanded == id;
        void Toggle()
        {
            expanded = isExpanded ? null : id;
            Render();
            if (expanded == id)
            {
                var item = Cards.Controls.Cast<Control>().FirstOrDefault(control => Equals(control.Tag, id));
                if (item is not null) viewport.Reveal(item);
            }
        }

        var title = new DashboardButton
        {
            Text = $"{Symbol(provider)}   {name}", Height = 22, AccessibleName = name + " · " + Tr("Last 12 hours"),
            TextAlign = ContentAlignment.MiddleLeft, Font = Typography(9, true), Trailing = isExpanded ? "⌄" : "›",
            Margin = new Padding(-4, -1, -4, 0)
        };
        title.Click += (_, _) => Toggle();
        Row(summary, title);
        if (usage is { } data)
        {
            var weekSelected = showingLocal && showingWeek;
            var count = weekSelected ? data.Week : data.Today;
            var numbers = Columns(SizeType.Percent, 100, SizeType.AutoSize, 0);
            var total = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = Padding.Empty, BackColor = Color.Transparent };
            var value = Label(count.Total.ToString("N0"), 16.5f, true, Ink);
            value.Name = "token-total";
            total.Controls.Add(value);
            total.Controls.Add(Label(Tr("Tokens").ToLowerInvariant(), 7.5f, false, Muted, new Padding(4, 9, 0, 0)));
            numbers.Controls.Add(total, 0, 0);
            if (data.Week.Total > 0)
                numbers.Controls.Add(new WeekBars(data.Days, tint, weekSelected) { Width = 50, Height = 21, Margin = new(2, 2, 0, 0) }, 1, 0);
            Row(summary, numbers);
            if (count.Total == 0)
                Row(summary, Label(Tr(provider == Provider.Claude && data.Week.Total == 0
                    ? "No local usage. Open a Claude Code session." : "No usage recorded in this period."), 7.5f, false, Muted));
            else if (provider.HasValue) Row(summary, Breakdown(count));
            if (data.Unreadable > 0) Row(summary, Label(Tr("Some session files could not be read."), 7.5f, false, Muted));
        }
        else Row(summary, Label(Tr("Reading session history…"), 7.5f, false, Muted));
        if (provider == Provider.Claude)
        {
            Row(summary, Label(Tr("Remaining quota"), 8, true, Muted, new Padding(0, 5, 0, 0)));
            AddQuotaRows(summary, Provider.Claude, tint);
        }
        MakeClickable(summary, title, Toggle);
        Row(group, summary);

        if (isExpanded && usage is not null && snapshot is { } captured)
        {
            var detail = Surface(ChartFill, Color.FromArgb(51, 113, 150, 172), new Padding(9));
            detail.Margin = new Padding(0, 4, 0, 0);
            Row(detail, Label(Tr("Last 12 hours"), 8.5f, true, Ink));
            if (usage.RecentHours.Any(hour => hour.Total > 0))
                Row(detail, new UsageChart(usage.RecentHours, captured.Updated, tint, provider.HasValue, Ink, Muted, ChartFill));
            else Row(detail, Label(Tr("No usage recorded in the last 12 hours."), 7.5f, false, Muted));
            if (provider is { } source && source.HasQuota())
            {
                var live = history.TryGetValue(source, out var readings) ? readings : [];
                var points = usage.QuotaHistory.Concat(live).Distinct().OrderBy(point => point.ObservedAt).ToArray();
                var quotaHeading = Columns(SizeType.Percent, 100, SizeType.AutoSize, 0);
                quotaHeading.Margin = new Padding(0, 4, 0, 0);
                quotaHeading.Controls.Add(Label(Tr("Quota used"), 8.5f, true, Ink), 0, 0);
                if (points.Length > 0) quotaHeading.Controls.Add(Label(Tr("100% limit"), 7.2f, false, Muted), 1, 0);
                Row(detail, quotaHeading);
                if (points.Length == 0) Row(detail, Label(Tr("No quota history yet."), 7.5f, false, Muted));
                else Row(detail, new QuotaChart(points, captured.Updated, tint, Violet, Ink, Muted, ChartFill));
            }
            Row(group, detail);
        }
        Cards.Controls.Add(group);
    }

    private static void MakeClickable(Control control, Control button, Action click)
    {
        if (control == button) return;
        control.Cursor = Cursors.Hand;
        control.Click += (_, _) => click();
        foreach (Control child in control.Controls) MakeClickable(child, button, click);
    }

    private static Control Breakdown(Tokens counts)
    {
        var panel = Stack();
        panel.ColumnCount = 3;
        for (var i = 0; i < 3; i++) panel.ColumnStyles.Add(new(SizeType.Percent, 100f / 3));
        var fields = new[] { ("Input", counts.Input), ("Cache", counts.Cached), ("Output", counts.Output) };
        for (var i = 0; i < fields.Length; i++)
        {
            var line = Stack();
            Row(line, Label(Tr(fields[i].Item1), 7.3f, false, Muted));
            Row(line, Label(fields[i].Item2.ToString("N0"), 8, true, Ink));
            panel.Controls.Add(line, i, 0);
        }
        return panel;
    }

    private static Control ProviderTitle(string name, string symbol, Color tint)
    {
        var panel = Columns(SizeType.Absolute, 26, SizeType.Percent, 100);
        panel.Controls.Add(new ProviderMark(symbol, tint) { Size = new Size(25, 16) }, 0, 0);
        panel.Controls.Add(Label(name, 9.2f, true, Ink), 1, 0);
        return panel;
    }

    private static string Symbol(Provider? id) => id switch
    {
        Provider.Codex => "</>", Provider.Antigravity => "✦", Provider.Claude => "✳",
        Provider.Kimi => "☾", Provider.Grok => "ϟ", Provider.OpenCode => "›_", Provider.Qwen => "⬡", _ => "✎"
    };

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

    private static DashboardButton Button(string text) => new()
    {
        Text = text, Height = 22, Margin = Padding.Empty, Dock = DockStyle.Fill,
        Font = Typography(9, true)
    };

    private static DashboardButton IconButton(string glyph, string text) => new()
    {
        Width = 34, Height = 26, Margin = new Padding(5, 0, 0, 0), Text = text, AccessibleName = text,
        Glyph = glyph, Fill = Color.FromArgb(111, 156, 186), Border = Color.FromArgb(128, 172, 199)
    };

    private static TableLayoutPanel Segments(DashboardButton first, DashboardButton second)
    {
        var separator = Surface(Segment, Color.FromArgb(103, 145, 171), new Padding(1));
        separator.ColumnCount = 2;
        separator.RowCount = 1;
        separator.RowStyles.Add(new(SizeType.Percent, 100));
        separator.ColumnStyles.Add(new(SizeType.Percent, 50));
        separator.ColumnStyles.Add(new(SizeType.Percent, 50));
        separator.AutoSize = false;
        separator.Height = 24;
        separator.Controls.Add(first, 0, 0);
        separator.Controls.Add(second, 1, 0);
        return separator;
    }

    private static Font Typography(float size, bool bold)
    {
        if (!Fonts.TryGetValue((size, bold), out var font))
            Fonts[(size, bold)] = font = new Font("Segoe UI", size, bold ? FontStyle.Bold : FontStyle.Regular);
        return font;
    }

    private static Label Label(string text, float size, bool bold, Color color, Padding padding = default) => new()
    {
        Text = text, AutoSize = true, ForeColor = color, BackColor = Color.Transparent,
        Font = Typography(size, bold), Margin = padding, UseMnemonic = false
    };

    private static TableLayoutPanel Stack(Padding padding = default) => new()
    {
        ColumnCount = 1, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
        BackColor = Color.Transparent, Padding = padding, Margin = Padding.Empty, Dock = DockStyle.Top
    };

    private static TableLayoutPanel Columns(SizeType first, float widthFirst, SizeType second, float widthSecond)
    {
        var panel = Stack();
        panel.ColumnCount = 2;
        panel.ColumnStyles.Add(new(first, widthFirst));
        panel.ColumnStyles.Add(new(second, widthSecond));
        return panel;
    }

    private static TableLayoutPanel Surface(Color color, Color outline, Padding padding) => new DashboardSurface(color, outline, 9)
    {
        ColumnCount = 1, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
        BackColor = Color.Transparent, Padding = padding, Margin = new Padding(0, 0, 0, 8), Dock = DockStyle.Top
    };

    private static TableLayoutPanel Card(Color tint) =>
        Surface(Mix(CardBase, tint, 0.11), Mix(CardBase, tint, 0.36), new Padding(10, 8, 10, 8));

    private static void Row(TableLayoutPanel panel, Control control)
    {
        var index = panel.RowCount++;
        panel.RowStyles.Add(new(SizeType.AutoSize));
        control.Dock = DockStyle.Top;
        panel.Controls.Add(control, 0, index);
    }

    private abstract class TransparentMeter : Control
    {
        protected TransparentMeter()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.SupportsTransparentBackColor, true);
            BackColor = Color.Transparent;
        }
    }

    private sealed class ProviderMark(string symbol, Color tint) : TransparentMeter
    {
        protected override void OnPaint(PaintEventArgs e) =>
            TextRenderer.DrawText(e.Graphics, symbol, Typography(8.4f, true), ClientRectangle, tint,
                                  TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix |
                                  TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter);
    }

    private sealed class QuotaMeter(double quota, Color tint) : TransparentMeter
    {
        protected override void OnPaint(PaintEventArgs e)
        {
            PaintRound(e.Graphics, ClientRectangle, 3, Color.FromArgb(44, tint), Color.Transparent);
            PaintRound(e.Graphics, new RectangleF(0, 0, (float)(Width * quota), Height), 3, tint, Color.Transparent);
        }
    }

    private sealed class WeekBars(Tokens[] days, Color tint, bool all) : TransparentMeter
    {
        protected override void OnPaint(PaintEventArgs e)
        {
            var peak = Math.Max(1, days.Max(day => day.Total));
            var slot = ClientSize.Width / (float)days.Length;
            for (var i = 0; i < days.Length; i++)
            {
                var bar = Math.Max(2f, (float)(ClientSize.Height * (double)days[i].Total / peak));
                PaintRound(e.Graphics, new RectangleF(i * slot + 1, Height - bar, Math.Max(2, slot - 3), bar), 2,
                           (all || i == days.Length - 1) ? tint : Color.FromArgb(105, tint), Color.Transparent);
            }
        }
    }
}
