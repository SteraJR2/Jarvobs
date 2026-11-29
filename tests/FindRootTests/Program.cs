using System;
using System.IO;
using JarvisLauncher;

int passed = 0;
int failed = 0;

void Check(string name, bool ok, string detail = "")
{
    if (ok)
    {
        Console.WriteLine($"PASS  {name}");
        passed++;
    }
    else
    {
        Console.WriteLine($"FAIL  {name}  [{detail}]");
        failed++;
    }
}

string NewTempDir()
{
    string path = Path.Combine(Path.GetTempPath(), "jarvis-root-test-" + Guid.NewGuid().ToString("N"));
    Directory.CreateDirectory(path);
    return path;
}

string root = NewTempDir();
string deep = Path.Combine(root, "sub", "deep");
Directory.CreateDirectory(deep);
File.WriteAllText(Path.Combine(root, "jarvis.ps1"), "");
File.WriteAllText(Path.Combine(root, "config.example.json"), "{}");

string? found = RootFinder.FindRoot(deep);
Check("FindRoot walks up to the folder with both markers", found == root, found ?? "null");
Check("FindRoot gives up after the level limit", RootFinder.FindRoot(deep, 2) is null,
      RootFinder.FindRoot(deep, 2) ?? "not null");

string scriptOnly = NewTempDir();
File.WriteAllText(Path.Combine(scriptOnly, "jarvis.ps1"), "");
Check("FindRoot requires both marker files", RootFinder.FindRoot(scriptOnly) is null,
      RootFinder.FindRoot(scriptOnly) ?? "not null");

string localOnly = NewTempDir();
string localDeep = Path.Combine(localOnly, "sub", "deep");
Directory.CreateDirectory(localDeep);
File.WriteAllText(Path.Combine(localOnly, "config.local.json"), "{}");
Check("FindRoot never trusts config.local.json alone", RootFinder.FindRoot(localDeep) is null,
      RootFinder.FindRoot(localDeep) ?? "not null");

var gate = new ActionGate();
bool first = gate.TryBegin();
bool second = gate.TryBegin();
bool busy = gate.IsBusy;
gate.End();
bool reopened = !gate.IsBusy && gate.TryBegin();
gate.End();
Check("action gate rejects a second click and reopens after end",
      first && !second && busy && reopened, $"{first}/{second}/{busy}/{reopened}");

string valid = "{\"obsRunning\":true,\"obsOwned\":true,\"helperRunning\":false,"
             + "\"websocketReachable\":true,\"replayBufferActive\":true,\"error\":null}";
StatusState? state = StatusParser.Parse(valid);
Check("status parser reads every field",
      state is { HasError: false, ObsRunning: true, ObsOwned: true, HelperRunning: false,
                 WebSocketReachable: true, ReplayBufferActive: true }, state?.ToString() ?? "null");

string unavailable = "{\"obsRunning\":false,\"obsOwned\":false,\"helperRunning\":false,"
                   + "\"websocketReachable\":false,\"replayBufferActive\":null,"
                   + "\"error\":\"status unavailable\"}";
Check("status parser flags an error instead of false facts",
      StatusParser.Parse(unavailable)?.HasError == true, "error field ignored");
Check("status parser rejects malformed json", StatusParser.Parse("not json") is null, "accepted");

foreach (string dir in new[] { root, scriptOnly, localOnly })
{
    try { Directory.Delete(dir, true); }
    catch (IOException) { }
}

Console.WriteLine($"{passed}/{passed + failed} passed");
return failed == 0 ? 0 : 1;
