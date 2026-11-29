using System;
using System.Text.Json;

namespace JarvisLauncher;

internal sealed record StatusState(
    bool ObsRunning,
    bool ObsOwned,
    bool HelperRunning,
    bool WebSocketReachable,
    bool? ReplayBufferActive,
    bool HasError);

internal static class StatusParser
{
    /// <summary>Parse one status line. A bad line is never shown as real state.</summary>
    public static StatusState? Parse(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            JsonElement obj = doc.RootElement;
            return new StatusState(
                GetBool(obj, "obsRunning"),
                GetBool(obj, "obsOwned"),
                GetBool(obj, "helperRunning"),
                GetBool(obj, "websocketReachable"),
                GetNullableBool(obj, "replayBufferActive"),
                HasError(obj));
        }
        catch (JsonException)
        {
            return null;
        }
        catch (ArgumentException)
        {
            return null;
        }
    }

    private static bool HasError(JsonElement obj) =>
        obj.TryGetProperty("error", out var value) &&
        value.ValueKind != JsonValueKind.Null &&
        value.ValueKind != JsonValueKind.Undefined;

    private static bool GetBool(JsonElement obj, string name) =>
        obj.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;

    private static bool? GetNullableBool(JsonElement obj, string name)
    {
        if (!obj.TryGetProperty(name, out var value)) return null;
        return value.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            _ => null,
        };
    }
}
