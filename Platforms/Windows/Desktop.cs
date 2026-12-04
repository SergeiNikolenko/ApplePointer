using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;

namespace ApplePointer;

internal sealed record DesktopWindow(nint Handle, uint Process, string Executable, string Class, Rectangle Bounds)
{
    public bool Taskbar => Class is "Shell_TrayWnd" or "Shell_SecondaryTrayWnd";
    public bool ShellSurface => Taskbar || Class is "Progman" or "WorkerW";
}

internal sealed class Desktop
{
    private readonly Dictionary<nint, Glyph> glyphs = new();
    private nint monitor;
    private nint primary;
    private Point lastWindowPoint;
    private DesktopWindow? hovered;
    private DesktopWindow? foreground;
    private double nextWindowCheck;
    private double nextDesktopCheck;
    private bool normalDesktop;

    public float Dpi { get; private set; } = 1;
    public Rectangle Monitor { get; private set; }

    public Desktop()
    {
        foreach (var (resource, glyph) in new (int, Glyph)[] {
            (32512, Glyph.Arrow), (32513, Glyph.Beam), (32515, Glyph.Cross), (32649, Glyph.Hand),
            (32644, Glyph.Horizontal), (32645, Glyph.Vertical), (32642, Glyph.DiagonalNWSE),
            (32643, Glyph.DiagonalNESW), (32646, Glyph.Move), (32648, Glyph.Forbidden)
        })
        {
            var cursor = Native.LoadCursorW(0, resource);
            if (cursor != 0)
                glyphs[cursor] = glyph;
        }
    }

    public bool TryGlyph(nint cursor, out Glyph glyph) => glyphs.TryGetValue(cursor, out glyph);

    public bool SystemAllowsOverlay(double now)
    {
        if (now < nextDesktopCheck)
            return normalDesktop;
        nextDesktopCheck = now + 0.22;
        var desktop = Native.OpenInputDesktop(0, false, 0x0001);
        if (desktop == 0)
            return normalDesktop = false;
        try
        {
            var name = new StringBuilder(128);
            return normalDesktop = Native.GetUserObjectInformation(desktop, 2, name, 256, out _) &&
                name.ToString().Equals("Default", StringComparison.OrdinalIgnoreCase);
        }
        finally
        {
            Native.CloseDesktop(desktop);
        }
    }

    public bool UpdateMonitor(Point point, out bool changed)
    {
        var current = Native.MonitorFromPoint(point, 0);
        changed = current != monitor;
        if (current == 0)
            return false;
        if (!changed)
            return true;
        var info = new Native.MonitorInfo { Size = Marshal.SizeOf<Native.MonitorInfo>() };
        if (!Native.GetMonitorInfo(current, ref info))
            return false;
        monitor = current;
        Monitor = info.Monitor.Bounds;
        Dpi = Native.GetDpiForMonitor(current, 0, out var dpi, out _) == 0 ? dpi / 96f : 1;
        return true;
    }

    public void Invalidate()
    {
        monitor = 0;
        nextWindowCheck = nextDesktopCheck = 0;
    }

    public (DesktopWindow? Hovered, DesktopWindow? Foreground, nint Control) Windows(Point point, double now, nint ownOverlay)
    {
        var hit = Native.WindowFromPoint(point);
        var window = hit == 0 ? 0 : Native.GetAncestor(hit, 2);
        if (window == ownOverlay)
            window = hit = 0;
        var active = Native.GetForegroundWindow();
        if (now >= nextWindowCheck || window != (hovered?.Handle ?? 0) || active != primary ||
            Math.Abs(point.X - lastWindowPoint.X) + Math.Abs(point.Y - lastWindowPoint.Y) > 20)
        {
            nextWindowCheck = now + 0.12;
            lastWindowPoint = point;
            primary = active;
            hovered = Identify(window);
            foreground = window == active ? hovered : Identify(active);
        }
        return (hovered, foreground, hit);
    }

    private static DesktopWindow? Identify(nint window)
    {
        if (window == 0)
            return null;
        Native.GetWindowThreadProcessId(window, out var pid);
        var name = new StringBuilder(128);
        Native.GetClassName(window, name, name.Capacity);
        var executable = "";
        try
        {
            using var process = Process.GetProcessById((int)pid);
            executable = process.ProcessName;
        }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
        }
        if (Native.DwmGetWindowAttribute(window, 9, out var bounds, Marshal.SizeOf<Native.Rect>()) != 0)
            Native.GetWindowRect(window, out bounds);
        return new DesktopWindow(window, pid, executable, name.ToString(), bounds.Bounds);
    }

    public bool FullScreen(DesktopWindow? window) => window is { ShellSurface: false } &&
        Math.Abs(window.Bounds.Left - Monitor.Left) <= 2 && Math.Abs(window.Bounds.Top - Monitor.Top) <= 2 &&
        Math.Abs(window.Bounds.Right - Monitor.Right) <= 2 && Math.Abs(window.Bounds.Bottom - Monitor.Bottom) <= 2;
}
