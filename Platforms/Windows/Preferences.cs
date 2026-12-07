using System;
using System.Drawing;
using System.Windows.Forms;

namespace ApplePointer;

internal sealed class Preferences : Form
{
    public Preferences(Settings settings, Action save, Icon icon)
    {
        Text = "ApplePointer Settings";
        Icon = icon;
        StartPosition = FormStartPosition.CenterScreen;
        AutoScaleMode = AutoScaleMode.Dpi;
        MinimizeBox = false;
        MaximizeBox = false;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        ClientSize = new Size(440, 580);

        var layout = new TableLayoutPanel
        {
            Dock = DockStyle.Fill, AutoScroll = true, Padding = new Padding(18, 13, 18, 13),
            ColumnCount = 2, RowCount = 0, GrowStyle = TableLayoutPanelGrowStyle.AddRows
        };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 63));
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 37));
        Controls.Add(layout);

        void Add(string name, Control control)
        {
            var row = layout.RowCount++;
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.Controls.Add(new Label { Text = name, AutoSize = true, Anchor = AnchorStyles.Left,
                Margin = new Padding(0, 5, 0, 5) }, 0, row);
            control.Anchor = AnchorStyles.Right;
            control.Margin = new Padding(0, 3, 0, 3);
            control.AccessibleName = name;
            layout.Controls.Add(control, 1, row);
        }
        void Section(string name)
        {
            var row = layout.RowCount++;
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            var label = new Label { Text = name, AutoSize = true, Font = new Font(Font, FontStyle.Bold),
                Margin = new Padding(0, row == 0 ? 0 : 12, 0, 4) };
            layout.Controls.Add(label, 0, row);
            layout.SetColumnSpan(label, 2);
        }
        void Toggle(string name, bool value, Action<bool> update)
        {
            var box = new CheckBox { Checked = value, AutoSize = true, AccessibleDescription = name };
            box.CheckedChanged += (_, _) => { update(box.Checked); save(); };
            Add(name, box);
        }
        void Choice(string name, bool second, string firstLabel, string secondLabel, Action<bool> update)
        {
            var box = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 120 };
            box.Items.AddRange([firstLabel, secondLabel]);
            box.SelectedIndex = second ? 1 : 0;
            box.SelectedIndexChanged += (_, _) => { update(box.SelectedIndex == 1); save(); };
            Add(name, box);
        }
        void Number(string name, double value, decimal minimum, decimal maximum, Action<double> update)
        {
            var number = new NumericUpDown { Minimum = minimum, Maximum = maximum, Width = 82,
                DecimalPlaces = minimum == 1 && maximum == 15 ? 0 : 1 };
            number.Increment = number.DecimalPlaces == 0 ? 1 : 0.1m;
            number.Value = (decimal)Math.Clamp(value, (double)minimum, (double)maximum);
            number.ValueChanged += (_, _) => { update((double)number.Value); save(); };
            Add(name, number);
        }

        Section("Pointer");
        Toggle("ApplePointer", settings.Enabled, on => settings.Enabled = on);
        Choice("Style", settings.Dot, "Arrow", "Dot", on => settings.Dot = on);
        Choice("Material", !settings.Glass, "Glass", "Classic", on => settings.Glass = !on);
        Number("Arrow size", settings.ArrowSize, 1, 2, scale => settings.ArrowSize = scale);
        Number("Dot size", settings.DotSize, 0.5m, 2, scale => settings.DotSize = scale);
        Number("Dot opacity", settings.DotOpacity, 0.5m, 1.5m, value => settings.DotOpacity = value);
        Number("Highlight contrast", settings.Contrast, 0.5m, 2, contrast => settings.Contrast = contrast);
        Toggle("Specular highlight", settings.Specular, on => settings.Specular = on);
        Toggle("Increase contrast", settings.HighContrast, on => settings.HighContrast = on);
        Toggle("Center dot", settings.CenterDot, on => settings.CenterDot = on);

        Section("Behavior");
        Toggle("Magnetic snap", settings.Magnetism, on => settings.Magnetism = on);
        Toggle("Fast-flight inertia", settings.Inertia, on => settings.Inertia = on);
        Toggle("Auto-hide when idle", settings.Autohide, on => settings.Autohide = on);
        Number("Idle time (seconds)", settings.IdleSeconds, 1, 15, seconds => settings.IdleSeconds = (int)seconds);
        Toggle("Hide while typing", settings.HideWhileTyping, on => settings.HideWhileTyping = on);
        Toggle("Shake to find", settings.ShakeToFind, on => settings.ShakeToFind = on);
        Toggle("Native resize cursors", settings.UseNativeResize, on => settings.UseNativeResize = on);

        Section("Apps");
        Toggle("Launch at login", Settings.StartsAtLogin(), Settings.StartAtLogin);
        var exclusions = new TextBox { Text = settings.ExcludedApps, Width = 148 };
        void CommitExclusions()
        {
            if (exclusions.Text == settings.ExcludedApps)
                return;
            settings.ExcludedApps = exclusions.Text;
            save();
        }
        exclusions.Validated += (_, _) => CommitExclusions();
        FormClosing += (_, _) => CommitExclusions();
        Add("Excluded apps (comma-separated)", exclusions);
    }
}
