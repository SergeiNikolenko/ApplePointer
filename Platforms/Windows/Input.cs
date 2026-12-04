using System;
using System.Runtime.InteropServices;

namespace ApplePointer;

internal sealed class Input : IDisposable
{
    private readonly Native.Hook keyboardCallback;
    private readonly Native.Hook mouseCallback;
    private nint keyboard, mouse;
    public double Typing { get; set; } = double.NegativeInfinity;
    public double Scrolling { get; private set; } = double.NegativeInfinity;

    public Input()
    {
        keyboardCallback = OnKey;
        mouseCallback = OnMouse;
    }

    public void Configure(bool typing, bool wheel)
    {
        var module = Native.GetModuleHandle(null);
        if (typing && keyboard == 0)
            keyboard = Native.SetWindowsHookExW(Native.KeyboardLowLevel, keyboardCallback, module, 0);
        if (!typing)
        {
            Remove(ref keyboard);
            Typing = double.NegativeInfinity;
        }
        if (wheel && mouse == 0)
            mouse = Native.SetWindowsHookExW(Native.MouseLowLevel, mouseCallback, module, 0);
        if (!wheel)
            Remove(ref mouse);
    }

    public static bool Pressed => Down(1) || Down(2) || Down(4);
    private static bool Down(int key) => (Native.GetAsyncKeyState(key) & 0x8000) != 0;

    private nint OnKey(int code, nint message, nint data)
    {
        if (code >= 0 && message == 0x0100 && !Down(0x11) && !Down(0x12) && !Down(0x5B) && !Down(0x5C))
        {
            var key = Marshal.ReadInt32(data);
            if (key is 8 or 13 or 32 or >= 0x30 and <= 0x5A or >= 0x60 and <= 0x6F or >= 0xBA and <= 0xE2)
                Typing = Program.Seconds;
        }
        return Native.CallNextHookEx(keyboard, code, message, data);
    }

    private nint OnMouse(int code, nint message, nint data)
    {
        if (code >= 0 && (message == Native.Wheel || message == 0x020E))
            Scrolling = Program.Seconds;
        return Native.CallNextHookEx(mouse, code, message, data);
    }

    private static void Remove(ref nint hook)
    {
        if (hook == 0)
            return;
        Native.UnhookWindowsHookEx(hook);
        hook = 0;
    }

    public void Dispose()
    {
        Remove(ref keyboard);
        Remove(ref mouse);
    }
}
