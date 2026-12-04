using System;
using System.Drawing;
using System.Linq;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using AutomationPoint = System.Windows.Point;

namespace ApplePointer;

internal sealed class Accessibility : IDisposable
{
    private sealed record Query(Point Point, nint Window, nint Control, uint Process, float Dpi, bool Text, bool Taskbar, long Generation);
    private sealed record Result(Query Query, Target? Target, double Time);
    private readonly AutoResetEvent work = new(false);
    private Query? pending;
    private Result? latest;
    private Query? previous;
    private double lastQuery;
    private long generation;
    private volatile bool disposed;

    public Accessibility()
    {
        var worker = new Thread(Run) { IsBackground = true, Name = "ApplePointer UI Automation" };
        worker.SetApartmentState(ApartmentState.MTA);
        worker.Start();
    }

    public void Invalidate()
    {
        generation++;
        previous = null;
        Volatile.Write(ref latest, null);
    }

    public Target? At(Point point, nint window, nint control, uint process, float dpi, bool text, bool taskbar, double now)
    {
        if (previous is not null && (previous.Window != window || previous.Control != control))
            Invalidate();
        var moved = previous is null || Math.Abs(point.X - previous.Point.X) + Math.Abs(point.Y - previous.Point.Y) >= 2;
        if (Volatile.Read(ref pending) is null && (previous is null || now - lastQuery >= (moved ? 0.04 : 0.28)))
        {
            previous = new Query(point, window, control, process, dpi, text, taskbar, generation);
            lastQuery = now;
            Volatile.Write(ref pending, previous);
            work.Set();
        }
        var result = Volatile.Read(ref latest);
        if (result?.Target is { } target && result.Query.Window == window && result.Query.Control == control && result.Query.Generation == generation &&
            now - result.Time < 0.75 && Contains(target.Bounds, point, 2 * dpi))
            return target;
        return null;
    }

    private static bool Contains(RectangleF bounds, Point point, float inset = 0) =>
        RectangleF.Inflate(bounds, inset, inset).Contains(point);

    private void Run()
    {
        while (true)
        {
            work.WaitOne();
            if (disposed)
                break;
            var query = Volatile.Read(ref pending);
            if (query is null)
                continue;
            Target? target = null;
            try
            {
                target = Find(query);
            }
            catch (Exception error) when (error is ElementNotAvailableException or InvalidOperationException
                or System.Runtime.InteropServices.COMException or ArgumentException
                or System.ComponentModel.Win32Exception or TimeoutException or UnauthorizedAccessException)
            {
                target = null;
            }
            Volatile.Write(ref latest, new Result(query, target, Program.Seconds));
            Volatile.Write(ref pending, null);
        }
        lock (work)
            work.Dispose();
    }

    private static Target? Find(Query query)
    {
        var position = new AutomationPoint(query.Point.X, query.Point.Y);
        if (query.Control != 0 && query.Control != query.Window)
        {
            var target = Resolve(AutomationElement.FromHandle(query.Control), position, query);
            if (target is not null)
                return target;
        }
        return Resolve(AutomationElement.FromPoint(position), position, query);
    }

    private static Target? Resolve(AutomationElement? candidate, AutomationPoint position, Query query)
    {
        for (var depth = 0; candidate is not null && depth < 7; depth++)
        {
            var info = candidate.Current;
            if (info.ProcessId != query.Process && !query.Taskbar)
                return null;
            var raw = info.BoundingRectangle;
            if (info.IsEnabled && !info.IsOffscreen && raw.Contains(position))
            {
                var bounds = RectangleF.FromLTRB((float)raw.Left, (float)raw.Top, (float)raw.Right, (float)raw.Bottom);
                var type = info.ControlType;
                if (query.Text && candidate.TryGetCurrentPattern(TextPattern.Pattern, out var value) && value is TextPattern text)
                {
                    var range = text.RangeFromPoint(position);
                    range.ExpandToEnclosingUnit(TextUnit.Line);
                    var line = range.GetBoundingRectangles().FirstOrDefault(rect =>
                        rect.Height >= 6 * query.Dpi && rect.Height <= 100 * query.Dpi &&
                        position.Y >= rect.Top - 3 * query.Dpi && position.Y <= rect.Bottom + 3 * query.Dpi);
                    if (!line.IsEmpty && line.Height > 0)
                        return new Target(new RectangleF(bounds.Left, (float)line.Top, bounds.Width, (float)line.Height), Kind.Beam);
                }
                if (query.Text && type == ControlType.Edit)
                    return new Target(bounds, Kind.Beam);
                if (bounds.Width >= 8 * query.Dpi && bounds.Height >= 8 * query.Dpi &&
                    bounds.Width <= 420 * query.Dpi && bounds.Height <= 150 * query.Dpi)
                {
                    if (type == ControlType.Slider || type == ControlType.ScrollBar || type == ControlType.Thumb)
                        return new Target(bounds, Kind.Slider);
                    if (type == ControlType.Button || type == ControlType.SplitButton || type == ControlType.Hyperlink
                        || type == ControlType.CheckBox || type == ControlType.RadioButton || type == ControlType.MenuItem
                        || type == ControlType.TabItem || type == ControlType.ComboBox || type == ControlType.ListItem
                        || type == ControlType.TreeItem || type == ControlType.DataItem)
                        return new Target(bounds, query.Taskbar ? Kind.Lift : Kind.Highlight);
                }
            }
            candidate = TreeWalker.ControlViewWalker.GetParent(candidate);
        }
        return null;
    }

    public void Dispose()
    {
        lock (work)
        {
            if (disposed)
                return;
            disposed = true;
            work.Set();
        }
    }
}
