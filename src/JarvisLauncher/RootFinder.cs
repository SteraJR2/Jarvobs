using System;
using System.IO;

namespace JarvisLauncher;

internal static class RootFinder
{
    public const string MissingRootMessage =
        "Status: put JarvisLauncher.exe beside jarvis.ps1 and config.example.json";

    /// <summary>
    /// Walk upward from a directory and return the first folder that contains
    /// both repository markers. A config.local.json by itself is not a marker.
    /// </summary>
    public static string? FindRoot(string startPath, int maxLevels = 5)
    {
        if (string.IsNullOrWhiteSpace(startPath)) return null;
        string current;
        try { current = Path.GetFullPath(startPath); }
        catch (Exception) { return null; }
        if (!Directory.Exists(current)) return null;

        for (int level = 0; level < Math.Max(0, maxLevels); level++)
        {
            if (File.Exists(Path.Combine(current, "jarvis.ps1")) &&
                File.Exists(Path.Combine(current, "config.example.json")))
            {
                return current;
            }
            string? parent = Directory.GetParent(current)?.FullName;
            if (parent is null || parent == current) return null;
            current = parent;
        }
        return null;
    }
}
