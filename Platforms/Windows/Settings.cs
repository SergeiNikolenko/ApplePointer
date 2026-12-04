using System;
using System.IO;
using System.Text.Json;
using Microsoft.Win32;

namespace ApplePointer;

internal sealed class Settings
{
    private static readonly string DirectoryPath =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ApplePointer");
    private static readonly string FilePath = Path.Combine(DirectoryPath, "settings.json");
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public bool Enabled { get; set; } = true;
    public bool Dot { get; set; }
    public bool Glass { get; set; } = true;
    public double ArrowSize { get; set; } = 1;
    public double DotSize { get; set; } = 1;
    public double DotOpacity { get; set; } = 1;
    public bool HighContrast { get; set; }
    public double Contrast { get; set; } = 1;
    public bool Specular { get; set; } = true;
    public bool CenterDot { get; set; }
    public bool Magnetism { get; set; } = true;
    public bool Inertia { get; set; } = true;
    public bool Autohide { get; set; } = true;
    public int IdleSeconds { get; set; } = 8;
    public bool HideWhileTyping { get; set; } = true;
    public bool ShakeToFind { get; set; } = true;
    public bool UseNativeResize { get; set; }
    public string ExcludedApps { get; set; } =
        "mstsc, msrdc, WindowsApp, RustDesk, AnyDesk, TeamViewer, Moonlight, OBS64, SnippingTool, ScreenClippingHost, ShareX, TwinDesk, macshare-winhelper, Wayline";

    public static Settings Load()
    {
        try
        {
            return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new Settings();
        }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException)
        {
            return new Settings();
        }
    }

    public void Save()
    {
        Directory.CreateDirectory(DirectoryPath);
        var temporary = FilePath + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(this));
        File.Move(temporary, FilePath, true);
    }

    public static bool StartsAtLogin()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKey);
        return key?.GetValue("ApplePointer") is string;
    }

    public static void StartAtLogin(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled)
            key.SetValue("ApplePointer", $"\"{Environment.ProcessPath}\"");
        else
            key.DeleteValue("ApplePointer", false);
    }
}
