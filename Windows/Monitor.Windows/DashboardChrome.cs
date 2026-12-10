using System.ComponentModel;
using System.Drawing.Drawing2D;

namespace TokenMonitor.Windows;

internal static class DashboardChrome
{
    public static readonly Color Ink = Color.FromArgb(240, 247, 252);
    public static readonly Color Muted = Color.FromArgb(188, 215, 234);
    public static readonly Color Background = Color.FromArgb(15, 42, 66);
    public static readonly Color LightBackground = Color.FromArgb(48, 86, 113);
    public static readonly Color Segment = Color.FromArgb(64, 107, 137);
    public static readonly Color Selected = Color.FromArgb(132, 176, 204);
    public static readonly Color Accent = Color.FromArgb(109, 224, 185);
    public static readonly Color Violet = Color.FromArgb(158, 175, 255);

    public static Color Mix(Color baseColor, Color over, double fraction) =>
        Color.FromArgb((int)(baseColor.R + (over.R - baseColor.R) * fraction),
                       (int)(baseColor.G + (over.G - baseColor.G) * fraction),
                       (int)(baseColor.B + (over.B - baseColor.B) * fraction));

    public static GraphicsPath Rounded(RectangleF bounds, float radius)
    {
        var path = new GraphicsPath();
        var diameter = Math.Min(Math.Min(bounds.Width, bounds.Height), radius * 2);
        if (diameter <= 0)
        {
            path.AddRectangle(bounds);
            return path;
        }
        path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
        path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
        path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }

    public static void PaintRound(Graphics graphics, RectangleF bounds, float radius, Color fill, Color border)
    {
        if (bounds.Width <= 0 || bounds.Height <= 0) return;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using var shape = Rounded(bounds, radius);
        using var brush = new SolidBrush(fill);
        graphics.FillPath(brush, shape);
        if (border.A == 0) return;
        using var pen = new Pen(border);
        graphics.DrawPath(pen, shape);
    }
}

internal sealed class DashboardSurface(Color fill, Color outline, int radius) : TableLayoutPanel
{
    protected override void OnPaintBackground(PaintEventArgs e)
    {
        base.OnPaintBackground(e);
        DashboardChrome.PaintRound(e.Graphics, new RectangleF(0.5f, 0.5f, Width - 1, Height - 1),
                                   radius * DeviceDpi / 96f, fill, outline);
    }
}

internal sealed class DashboardButton : Button
{
    [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
    public Color Fill { get; set; } = Color.Transparent;
    [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
    public Color Border { get; set; } = Color.Transparent;
    [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
    public string? Glyph { get; init; }
    [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
    public string? Trailing { get; init; }
    [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
    public bool Selected { get; set; }

    private bool hover;

    public DashboardButton()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.SupportsTransparentBackColor, true);
        BackColor = Color.Transparent;
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        ForeColor = DashboardChrome.Ink;
        Cursor = Cursors.Hand;
        TabStop = true;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        var scale = DeviceDpi / 96f;
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1, Height - 1);
        var fill = Selected ? DashboardChrome.Selected : Fill;
        if (hover && Enabled)
            fill = fill.A != 0 ? DashboardChrome.Mix(fill, Color.White, 0.12) : Color.FromArgb(27, Color.White);
        var border = Focused && ShowFocusCues ? DashboardChrome.Muted : Border;
        DashboardChrome.PaintRound(graphics, bounds, scale * 6, fill, border);

        var inset = (int)(4 * scale);
        var flags = TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter |
                    TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding;
        var color = Enabled ? ForeColor : DashboardChrome.Muted;
        if (Glyph is not null)
        {
            using var iconFont = new Font("Segoe Fluent Icons", 10.2f, FontStyle.Regular);
            TextRenderer.DrawText(graphics, Glyph, iconFont, ClientRectangle, color,
                                  flags | TextFormatFlags.HorizontalCenter);
        }
        else
        {
            var left = TextAlign == ContentAlignment.MiddleLeft;
            var reserved = string.IsNullOrEmpty(Trailing) ? 0 : 18;
            TextRenderer.DrawText(graphics, Text, Font, Rectangle.FromLTRB(inset, 0, Math.Max(inset, Width - inset - reserved), Height),
                                  color, flags | (left ? TextFormatFlags.Left : TextFormatFlags.HorizontalCenter));
            if (Trailing is not null)
                TextRenderer.DrawText(graphics, Trailing, Font, new Rectangle(Width - 16, 0, 14, Height),
                                      DashboardChrome.Muted, flags | TextFormatFlags.HorizontalCenter);
        }
    }

    protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); hover = true; Invalidate(); }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hover = false; Invalidate(); }
    protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }
}
