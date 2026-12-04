using System;
using System.Diagnostics;
using System.Threading;

namespace ApplePointer;

internal sealed class CursorLease : IDisposable
{
    private readonly bool available = Native.MagInitialize();
    private EventWaitHandle? hiddenEvent;
    private EventWaitHandle? readyEvent;
    private double retryAt;
    private Process? watchdog;
    private bool hidden;

    public bool OwnsCursor => hidden;

    public bool MagnifierActive => available && Native.MagGetFullscreenTransform(out var scale, out _, out _) &&
        Math.Abs(scale - 1) > 0.01;

    public bool Hide()
    {
        if (hidden)
            return true;
        if (!available || Program.Seconds < retryAt || MagnifierActive || !EnsureWatchdog())
            return false;
        hiddenEvent!.Set();
        hidden = Native.MagShowSystemCursor(false);
        if (!hidden)
        {
            hiddenEvent.Reset();
            retryAt = Program.Seconds + 1;
        }
        return hidden;
    }

    private bool EnsureWatchdog()
    {
        if (watchdog is { HasExited: false })
            return readyEvent?.WaitOne(0) == true;
        watchdog?.Dispose();
        hiddenEvent?.Dispose();
        readyEvent?.Dispose();
        try
        {
            var name = "Local\\ApplePointer.Cursor." + Guid.NewGuid().ToString("N");
            hiddenEvent = new EventWaitHandle(false, EventResetMode.ManualReset, name);
            readyEvent = new EventWaitHandle(false, EventResetMode.ManualReset, name + ".Ready");
            var start = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false, CreateNoWindow = true };
            start.ArgumentList.Add("--restore-cursor-for");
            start.ArgumentList.Add(Environment.ProcessId.ToString(System.Globalization.CultureInfo.InvariantCulture));
            start.ArgumentList.Add(name);
            watchdog = Process.Start(start);
            return false;
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException or UnauthorizedAccessException)
        {
            retryAt = Program.Seconds + 2;
            return false;
        }
    }

    public void Release()
    {
        if (hidden && Native.MagShowSystemCursor(true))
        {
            hidden = false;
            hiddenEvent?.Reset();
        }
    }

    public static int RestoreAfterExit(int owner, string token)
    {
        try
        {
            using var hidden = EventWaitHandle.OpenExisting(token);
            using var ready = EventWaitHandle.OpenExisting(token + ".Ready");
            try
            {
                using var parent = Process.GetProcessById(owner);
                ready.Set();
                parent.WaitForExit();
            }
            catch (ArgumentException)
            {
            }
            if (!hidden.WaitOne(0))
                return 0;
            if (!Native.MagInitialize())
                return 1;
            try
            {
                for (var attempt = 0; attempt < 15; attempt++)
                {
                    if (Native.MagShowSystemCursor(true))
                        return 0;
                    Thread.Sleep(200);
                }
                return 1;
            }
            finally
            {
                Native.MagUninitialize();
            }
        }
        catch (Exception error) when (error is WaitHandleCannotBeOpenedException or UnauthorizedAccessException)
        {
            return 1;
        }
    }

    public void Dispose()
    {
        Release();
        watchdog?.Dispose();
        hiddenEvent?.Dispose();
        readyEvent?.Dispose();
        if (available)
            Native.MagUninitialize();
    }
}
