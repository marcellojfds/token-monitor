using System.Drawing.Drawing2D;
using TokenMonitor.Core;
using static TokenMonitor.Windows.UiText;

namespace TokenMonitor.Windows;

internal abstract class ChartControl : Control
{
    protected readonly Color Ink;
    protected readonly Color Muted;
    protected readonly Color Surface;

    protected ChartControl(Color ink, Color muted, Color surface)
    {
        Ink = ink;
        Muted = muted;
        Surface = surface;
        DoubleBuffered = true;
        ResizeRedraw = true;
        Font = new Font("Segoe UI", 8);
        BackColor = surface;
    }

    protected void Write(Graphics g, string text, int x, int y, Color color) =>
        TextRenderer.DrawText(g, text, Font, new Point(x, y), color, TextFormatFlags.NoPadding);

    protected static string Compact(long value) => value >= 1_000_000 ? $"{value / 1_000_000.0:0.#}M"
        : value >= 1000 ? $"{value / 1000.0:0.#}K" : value.ToString();
}

internal sealed class UsageChart : ChartControl
{
    private readonly Tokens[] hours;
    private readonly DateTimeOffset start;
    private readonly Color tint;
    private readonly bool showCounts;
    private readonly int peak;
    private int active;

    public UsageChart(Tokens[] hours, DateTimeOffset end, Color tint, bool showCounts, Color ink, Color muted, Color surface)
        : base(ink, muted, surface)
    {
        this.hours = hours;
        this.tint = tint;
        this.showCounts = showCounts;
        start = end.AddHours(-Usage.Hours);
        peak = Enumerable.Range(0, hours.Length).MaxBy(i => hours[i].Total);
        active = peak;
        Height = showCounts ? 145 : 111;
        AccessibleName = Tr("Last 12 hours");
        SetAccessibleValue();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        var g = e.Graphics;
        const int left = 43, top = 9, height = 63;
        var width = Math.Max(12, Width - left - 4);
        var unit = width / (float)hours.Length;
        var maximum = Math.Max(1, hours[peak].Total);
        using var grid = new Pen(Color.FromArgb(70, Muted));
        for (var row = 0; row < 3; row++)
        {
            var y = top + row * height / 2;
            var value = (long)(maximum * (1 - row / 2.0));
            g.DrawLine(grid, left, y, left + width, y);
            Write(g, Compact(value), 2, y - 6, Muted);
        }
        using var strong = new SolidBrush(tint);
        using var faint = new SolidBrush(Color.FromArgb(131, tint));
        for (var i = 0; i < hours.Length; i++)
        {
            var barHeight = (float)(height * (double)hours[i].Total / maximum);
            g.FillRectangle(i == active ? strong : faint, left + unit * i + 2, top + height - barHeight,
                            Math.Max(1, unit - 4), barHeight);
        }
        for (var i = 0; i < hours.Length; i += 4)
            Write(g, start.AddHours(i).ToLocalTime().ToString("t"), left + (int)(i * unit), top + height + 4, Muted);

        var from = start.AddHours(active);
        Write(g, $"{from.ToLocalTime():t}–{from.AddHours(1).ToLocalTime():t}   ·   {hours[active].Total:N0} {Tr("Tokens").ToLowerInvariant()}",
              2, top + height + 20, Ink);
        if (showCounts)
        {
            var selected = hours[active];
            var fields = new[] { ("Input", selected.Input), ("Cache", selected.Cached), ("Output", selected.Output) };
            for (var i = 0; i < fields.Length; i++)
            {
                var column = 2 + i * (Width - 3) / fields.Length;
                Write(g, Tr(fields[i].Item1), column, top + height + 37, Muted);
                Write(g, fields[i].Item2.ToString("N0"), column, top + height + 51, Ink);
            }
        }
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        var index = Math.Clamp((int)((e.X - 43) * hours.Length / (double)Math.Max(12, Width - 47)), 0, hours.Length - 1);
        if (active == index) return;
        active = index;
        SetAccessibleValue();
        Invalidate();
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        base.OnMouseLeave(e);
        active = peak;
        SetAccessibleValue();
        Invalidate();
    }

    private void SetAccessibleValue() => AccessibleDescription =
        $"{start.AddHours(active).ToLocalTime():t} · {hours[active].Total:N0} {Tr("Tokens")}";
}

internal sealed class QuotaChart : ChartControl
{
    private readonly QuotaPoint[] points;
    private readonly DateTimeOffset start;
    private readonly DateTimeOffset end;
    private readonly Color shortColor;
    private readonly Color longColor;

    public QuotaChart(QuotaPoint[] points, DateTimeOffset captured, Color shortColor, Color longColor,
                      Color ink, Color muted, Color surface) : base(ink, muted, surface)
    {
        Height = 112;
        this.points = points;
        this.shortColor = shortColor;
        this.longColor = longColor;
        end = points.LastOrDefault()?.ObservedAt is { } latest && latest > captured ? latest : captured;
        start = end.AddHours(-Usage.Hours);
        AccessibleName = Tr("Quota used");
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        const int left = 40, top = 8, height = 61;
        var width = Math.Max(12, Width - left - 5);
        using var grid = new Pen(Color.FromArgb(70, Muted));
        g.DrawLine(grid, left, top, left + width, top);
        g.DrawLine(grid, left, top + height, left + width, top + height);
        Write(g, "100%", 2, top - 5, Muted);
        Write(g, "0%", 2, top + height - 5, Muted);
        Write(g, start.ToLocalTime().ToString("t"), left, top + height + 4, Muted);
        Write(g, end.AddHours(-4).ToLocalTime().ToString("t"), left + width * 2 / 3, top + height + 4, Muted);

        Draw(QuotaInterval.FiveHours, shortColor, "5 hours", 2);
        Draw(QuotaInterval.Week, longColor, "Week", Width / 2);

        void Draw(QuotaInterval interval, Color tint, string label, int labelX)
        {
            using var dot = new SolidBrush(tint);
            using var pen = new Pen(tint, 1.4f);
            PointF? previous = null;
            QuotaPoint? latest = null;
            foreach (var point in points.Where(p => p.Interval == interval && p.ObservedAt >= start))
            {
                var x = left + (float)((point.ObservedAt - start).TotalHours / Usage.Hours * width);
                var y = top + (1 - (float)point.Used) * height;
                var next = new PointF(x, y);
                if (previous is { } last && latest is { } earlier && earlier.ResetsAt == point.ResetsAt)
                    g.DrawLine(pen, last, next);
                g.FillEllipse(dot, x - 2, y - 2, 4, 4);
                previous = next;
                latest = point;
            }
            if (latest is not null) Write(g, Tr(label) + " " + latest.Used.ToString("P0"), labelX, top + height + 22, tint);
        }
    }
}
