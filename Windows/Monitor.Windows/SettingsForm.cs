using System.Diagnostics;
using System.Text.Json;
using TokenMonitor.Core;
using static TokenMonitor.Windows.UiText;

namespace TokenMonitor.Windows;

internal sealed class SettingsForm : Form
{
    private readonly Provider[] providers = Enum.GetValues<Provider>();
    private readonly CheckedListBox sources = new() { Name = "local-providers", CheckOnClick = true, Dock = DockStyle.Fill, IntegralHeight = false };
    private readonly ListBox manualList = new() { Dock = DockStyle.Fill, IntegralHeight = false };
    private readonly TextBox name = new() { MaxLength = 70, PlaceholderText = Tr("Provider name"), Width = 163 };
    private readonly TextBox count = new() { MaxLength = 24, PlaceholderText = Tr("Tokens"), Width = 163 };
    private readonly Label feedback = new() { AutoSize = true, ForeColor = Color.Firebrick };
    private readonly List<ManualProvider> manual;

    public Preferences Result => new(sources.CheckedIndices.Cast<int>().Select(index => providers[index]).ToHashSet(), manual);

    public SettingsForm(Preferences current, Func<Provider, bool, bool> setProviderEnabled)
    {
        manual = current.Copy().Manual;
        Text = Tr("Settings");
        StartPosition = FormStartPosition.CenterScreen;
        ShowInTaskbar = false;
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        Font = new Font("Segoe UI", 9);
        ClientSize = new Size(425, 495);

        foreach (var provider in providers) sources.Items.Add(provider.Name(), current.Enabled.Contains(provider));
        sources.ItemCheck += (_, e) =>
        {
            if (!setProviderEnabled(providers[e.Index], e.NewValue == CheckState.Checked))
                e.NewValue = e.CurrentValue;
        };
        LoadManualList();
        var layout = new TableLayoutPanel { ColumnCount = 1, RowCount = 9, Dock = DockStyle.Fill, Padding = new(12) };
        layout.ColumnStyles.Add(new(SizeType.Percent, 100));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.Percent, 49));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.Percent, 51));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.RowStyles.Add(new(SizeType.AutoSize));
        layout.Controls.Add(new Label { Text = Tr("Local providers"), AutoSize = true }, 0, 0);
        layout.Controls.Add(sources, 0, 1);
        layout.Controls.Add(new Label { Text = Tr("Local providers update immediately."), AutoSize = true }, 0, 2);
        layout.Controls.Add(Row(Action("Connect Claude Code quotas", ConnectClaude), Action("Quota setup guide", OpenClaudeGuide)), 0, 3);
        layout.Controls.Add(new Label { Text = Tr("Manual providers"), AutoSize = true }, 0, 4);
        layout.Controls.Add(manualList, 0, 5);
        var edits = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false };
        var addRow = Row(name, Action("Add", Add), Action("Remove", Remove));
        var recordRow = Row(count, Action("Record", Record));
        edits.Controls.Add(addRow);
        edits.Controls.Add(recordRow);
        layout.Controls.Add(edits, 0, 6);
        layout.Controls.Add(feedback, 0, 7);

        var cancel = new Button { Text = Tr("Cancel"), AutoSize = true, DialogResult = DialogResult.Cancel };
        var save = new Button { Text = Tr("Save"), AutoSize = true, DialogResult = DialogResult.OK };
        var footer = Row(cancel, save);
        footer.FlowDirection = FlowDirection.RightToLeft;
        footer.Dock = DockStyle.Fill;
        CancelButton = cancel;
        layout.Controls.Add(footer, 0, 8);
        Controls.Add(layout);
    }

    private void ConnectClaude()
    {
        if (Environment.ProcessPath is not { } executable) return;
        try
        {
            var connected = ClaudeQuota.Connect(ProviderPaths.ClaudeHome, executable);
            if (connected) sources.SetItemChecked(Array.IndexOf(providers, Provider.Claude), true);
            MessageBox.Show(this, Tr(connected
                ? "Start a new Claude Code session and send a message."
                : "Claude Code already has a status line. See the setup guide to connect it."), Tr("Connect Claude Code quotas"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
        {
            MessageBox.Show(this, Tr("Could not configure Claude Code quotas."), Tr("Connect Claude Code quotas"));
        }
    }

    private static void OpenClaudeGuide() => Process.Start(new ProcessStartInfo(
        "https://github.com/marcellojfds/token-monitor/blob/main/docs/install-windows.md#claude-code-account-quotas") { UseShellExecute = true });

    private void Add()
    {
        var label = name.Text.Trim();
        if (label.Length == 0 || manual.Any(item => item.Name.Equals(label, StringComparison.CurrentCultureIgnoreCase)))
        {
            feedback.Text = Tr("Enter a unique provider name.");
            return;
        }
        manual.Add(new(Guid.NewGuid(), label, []));
        name.Clear();
        feedback.Text = "";
        LoadManualList(manual.Count - 1);
    }

    private void Remove()
    {
        if (manualList.SelectedIndex < 0) return;
        manual.RemoveAt(manualList.SelectedIndex);
        feedback.Text = "";
        LoadManualList();
    }

    private void Record()
    {
        if (manualList.SelectedIndex < 0 || !long.TryParse(count.Text, out var total) || total <= 0)
        {
            feedback.Text = Tr("Pick a provider and enter a positive whole number.");
            return;
        }
        var index = manualList.SelectedIndex;
        manual[index].Readings.Add(new(DateTimeOffset.Now, total));
        count.Clear();
        feedback.Text = "";
        LoadManualList(index);
    }

    private void LoadManualList(int selected = -1)
    {
        manualList.Items.Clear();
        foreach (var item in manual)
        {
            var total = item.Readings.Aggregate(0L, (sum, reading) => Tokens.Sum(sum, reading.Count));
            manualList.Items.Add($"{item.Name}   ·   {total:N0}");
        }
        if (selected >= 0) manualList.SelectedIndex = selected;
    }

    private static FlowLayoutPanel Row(params Control[] controls)
    {
        var row = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = Padding.Empty };
        row.Controls.AddRange(controls);
        return row;
    }

    private static Button Action(string title, Action action)
    {
        var button = new Button { Text = Tr(title), AutoSize = true };
        button.Click += (_, _) => action();
        return button;
    }
}
