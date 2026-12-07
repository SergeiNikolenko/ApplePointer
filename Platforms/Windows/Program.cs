using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace ApplePointer;

internal static class Program
{
    private static readonly Stopwatch Clock = Stopwatch.StartNew();
    public static double Seconds => Clock.Elapsed.TotalSeconds;

    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length == 3 && args[0] == "--restore-cursor-for" && int.TryParse(args[1], out var owner))
            return CursorLease.RestoreAfterExit(owner, args[2]);

        using var mutex = new Mutex(true, "Local\\ApplePointer", out var first);
        if (!first)
            return 0;

        ApplicationConfiguration.Initialize();
        Application.SetColorMode(SystemColorMode.System);
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
        using var application = new PointerApplication();
        Application.Run(application);
        return 0;
    }
}

internal sealed class PointerApplication : ApplicationContext
{
    private sealed class Messages(Action<int, nint> receive) : NativeWindow, IDisposable
    {
        public void Create() => CreateHandle(new CreateParams { Caption = "ApplePointer" });
        protected override void WndProc(ref Message message)
        {
            receive(message.Msg, message.WParam);
            if (message.Msg != Native.CloseWindow)
                base.WndProc(ref message);
        }
        public void Dispose() => DestroyHandle();
    }

    private readonly Settings settings = Settings.Load();
    private readonly Motion motion = new();
    private readonly Desktop desktop = new();
    private readonly Accessibility accessibility = new();
    private readonly Overlay overlay = new();
    private readonly CursorLease cursor = new();
    private readonly Input input = new();
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 16 };
    private readonly Messages messages;
    private readonly NotifyIcon tray;
    private readonly ContextMenuStrip menu = new();
    private readonly ToolStripMenuItem enabled = new("ApplePointer");
    private readonly Icon icon;
    private Preferences? preferences;
    private string[] exclusions = [];
    private double lastMove = Program.Seconds, lastSample = double.NegativeInfinity, suspendedUntil;
    private bool dark, sessionLocked, rendering, disposed;
    private Target? previousTarget;

    public PointerApplication()
    {
        icon = Icon.ExtractAssociatedIcon(Environment.ProcessPath!) ?? (Icon)SystemIcons.Application.Clone();
        var preferencesItem = new ToolStripMenuItem("Settings…", null, (_, _) => OpenSettings());
        var exit = new ToolStripMenuItem("Quit ApplePointer", null, (_, _) => ExitThread());
        enabled.Click += (_, _) => Toggle();
        menu.Items.AddRange([enabled, preferencesItem, new ToolStripSeparator(), exit]);
        tray = new NotifyIcon { Icon = icon, Text = "ApplePointer", ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => OpenSettings();

        messages = new Messages(Receive);
        messages.Create();
        if (Native.RegisterHotKey(messages.Handle, 1, 0x400B, (uint)Keys.P))
            enabled.ShortcutKeyDisplayString = "Ctrl+Alt+Win+P";
        Native.WTSRegisterSessionNotification(messages.Handle, 0);
        Configure();
        timer.Tick += (_, _) => Tick();
        timer.Start();
    }

    private void OpenSettings()
    {
        if (preferences is { IsDisposed: false })
        {
            preferences.Activate();
            return;
        }
        preferences = new Preferences(settings, Save, icon);
        preferences.Show();
    }

    private void Receive(int message, nint arg)
    {
        if (message == Native.CloseWindow)
            ExitThread();
        if (message == Native.Hotkey && arg == 1)
            Toggle();
        if (message == Native.SessionChange)
        {
            if (arg is 2 or 4 or 7)
                sessionLocked = true;
            if (arg is 1 or 3 or 8)
                sessionLocked = false;
        }
        if (message is Native.SessionChange or Native.DisplayChange or Native.PowerBroadcast)
        {
            desktop.Invalidate();
            suspendedUntil = Program.Seconds + 0.4;
            Suspend();
        }
    }

    private void Toggle()
    {
        settings.Enabled = !settings.Enabled;
        preferences?.Close();
        Save();
    }

    private void Save()
    {
        Configure();
        try
        {
            settings.Save();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            MessageBox.Show("Settings could not be saved.", "ApplePointer", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    private void Configure()
    {
        exclusions = (settings.ExcludedApps ?? "").Split([',', ';'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Select(name => name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? name[..^4] : name)
            .ToArray();
        enabled.Checked = settings.Enabled;
        input.Configure(settings.Enabled && settings.HideWhileTyping, settings.Enabled);
        Suspend();
    }

    private void Release()
    {
        cursor.Release();
        overlay.Hide();
    }

    private void Suspend()
    {
        Release();
        if (rendering)
            accessibility.Invalidate();
        rendering = false;
        motion.Reset();
        previousTarget = null;
    }

    private bool Excluded(DesktopWindow? window) => window is not null &&
        exclusions.Contains(window.Executable, StringComparer.OrdinalIgnoreCase);

    private void Tick()
    {
        var now = Program.Seconds;
        if (!settings.Enabled || sessionLocked || now < suspendedUntil || !desktop.SystemAllowsOverlay(now) || cursor.MagnifierActive)
        {
            Suspend();
            timer.Interval = 100;
            return;
        }

        var native = Native.CursorInfo.Read();
        if (native.Cursor == 0 || (native.Flags & 2) != 0 || (!cursor.OwnsCursor && (native.Flags & 1) == 0)
            || !desktop.UpdateMonitor(native.Position, out var monitorChanged))
        {
            Suspend();
            timer.Interval = 50;
            return;
        }
        if (monitorChanged)
        {
            accessibility.Invalidate();
            motion.Reset();
        }
        var (hovered, foreground, control) = desktop.Windows(native.Position, now, overlay.Handle);
        if (Excluded(hovered) || Excluded(foreground) || desktop.FullScreen(hovered) ||
            (foreground?.Executable is "ScreenClippingHost" or "SnippingTool"))
        {
            Suspend();
            timer.Interval = 50;
            return;
        }

        var dpi = desktop.Dpi;
        var point = native.Position;
        var pressed = Input.Pressed;
        var sample = motion.Sample(now, point, dpi, settings);
        var scrolling = now - input.Scrolling < 0.15;
        if (sample.Jump || scrolling && previousTarget is not null)
            accessibility.Invalidate();
        if (sample.Moved || pressed || scrolling)
            lastMove = now;
        if (pressed || sample.Moved && (sample.Distance >= 8 || now - input.Typing > 0.12))
            input.Typing = double.NegativeInfinity;

        if (!desktop.TryGlyph(native.Cursor, out var glyph) ||
            (settings.UseNativeResize && glyph is Glyph.Horizontal or Glyph.Vertical or Glyph.DiagonalNESW or Glyph.DiagonalNWSE))
        {
            Suspend();
            timer.Interval = 32;
            return;
        }
        rendering = true;
        var target = !pressed && !sample.Fast && !scrolling && hovered is not null &&
            hovered.Process != Environment.ProcessId &&
            ((settings.Magnetism && glyph is Glyph.Arrow or Glyph.Hand) || glyph == Glyph.Beam)
            ? accessibility.At(point, hovered.Handle, control, hovered.Process, dpi, glyph == Glyph.Beam, hovered.Taskbar, now)
            : null;

        if (pressed && previousTarget is { } prior && RectangleF.Inflate(prior.Bounds, 4 * dpi, 4 * dpi).Contains(point))
            target = prior;
        previousTarget = target;

        if (now - lastSample >= 0.12)
            SampleLuma(point, dpi, now);
        var hidden = !pressed && (settings.Autohide && now - lastMove >= Math.Clamp(settings.IdleSeconds, 1, 15) ||
            settings.HideWhileTyping && now - input.Typing >= 0.06 && !double.IsNegativeInfinity(input.Typing));
        var state = motion.Render(target, glyph, pressed, hidden, dark, !SystemInformation.IsMenuAnimationEnabled, dpi, settings);
        if (!overlay.Draw(state, point, desktop.Monitor, settings, dpi))
        {
            Release();
            timer.Interval = 50;
            return;
        }
        if (!cursor.Hide() && target is null)
            overlay.Hide();
        timer.Interval = state.Alpha <= 0.012f ? 50 : 16;
    }

    private void SampleLuma(Point point, float dpi, double now)
    {
        lastSample = now;
        var step = Math.Max(10, (int)Math.Round(10 * dpi));
        var margin = Math.Max(3, (int)Math.Round(3 * dpi));
        var ink = overlay.InkBounds;
        var probes = new Point[]
        {
            new(point.X - step, point.Y - step),
            new(point.X + step, point.Y - step),
            new(point.X - step, point.Y + step),
            new(ink.Left - margin, point.Y),
            new(ink.Right + margin, point.Y),
            new(point.X, ink.Top - margin),
            new(point.X, ink.Bottom + margin),
        };
        foreach (var probe in probes)
        {
            if (!desktop.Monitor.Contains(probe) || (!ink.IsEmpty && ink.Contains(probe)))
                continue;
            var dc = Native.GetDC(0);
            if (dc == 0)
                return;
            var color = Native.GetPixel(dc, probe.X, probe.Y);
            Native.ReleaseDC(0, dc);
            if (color == uint.MaxValue)
                continue;
            var luma = ((color & 255) * 0.2126 + (color >> 8 & 255) * 0.7152 + (color >> 16 & 255) * 0.0722) / 255;
            if (luma < 0.43 || luma > 0.57)
                dark = luma < 0.43;
            return;
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing && !disposed)
        {
            disposed = true;
            timer.Dispose();
            Release();
            input.Dispose();
            accessibility.Dispose();
            cursor.Dispose();
            overlay.Dispose();
            Native.UnregisterHotKey(messages.Handle, 1);
            Native.WTSUnRegisterSessionNotification(messages.Handle);
            messages.Dispose();
            preferences?.Dispose();
            tray.Visible = false;
            tray.Dispose();
            menu.Dispose();
            icon.Dispose();
        }
        base.Dispose(disposing);
    }
}
