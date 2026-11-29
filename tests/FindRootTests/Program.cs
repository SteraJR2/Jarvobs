using System;
using System.Diagnostics;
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

string releaseDir = NewTempDir();
File.WriteAllText(Path.Combine(releaseDir, "JarvisLauncher.exe"), "");
File.WriteAllText(Path.Combine(releaseDir, "jarvis.ps1"), "");
File.WriteAllText(Path.Combine(releaseDir, "config.example.json"), "{}");
Check("release layout with exe and both markers is found",
      RootFinder.FindRoot(releaseDir) == releaseDir,
      RootFinder.FindRoot(releaseDir) ?? "null");

string randomExeDir = NewTempDir();
File.WriteAllText(Path.Combine(randomExeDir, "JarvisLauncher.exe"), "");
string? randomRoot = RootFinder.FindRoot(randomExeDir, 1);
Check("exe alone in a random folder is not treated as a root", randomRoot is null,
      randomRoot ?? "not null");
Check("missing root message names both markers and the exe",
      RootFinder.MissingRootMessage.Contains("JarvisLauncher.exe") &&
      RootFinder.MissingRootMessage.Contains("jarvis.ps1") &&
      RootFinder.MissingRootMessage.Contains("config.example.json"),
      RootFinder.MissingRootMessage);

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

string spawnScript = Path.Combine(root, "spawn-child.ps1");
string childPidFile = Path.Combine(root, "child.pid");
File.WriteAllText(spawnScript,
    "param([string]$PidFile)\n" +
    "$child = Start-Process -FilePath 'powershell.exe' " +
    "-ArgumentList @('-NoProfile','-Command','Start-Sleep -Seconds 5') " +
    "-RedirectStandardOutput \"$PidFile.out\" -RedirectStandardError \"$PidFile.err\" -PassThru\n" +
    "[IO.File]::WriteAllText($PidFile, [string]$child.Id)\n" +
    "Write-Output 'parent-done'\n");
var actionTask = PowerShellRunner.RunActionAsync(spawnScript, "-PidFile", childPidFile);
bool actionReturned = actionTask.Wait(TimeSpan.FromSeconds(3));
if (File.Exists(childPidFile) && int.TryParse(File.ReadAllText(childPidFile), out int childId))
{
    try { Process.GetProcessById(childId).Kill(); } catch (ArgumentException) { }
}
_ = actionTask.ContinueWith(t => { _ = t.Exception; }, TaskContinuationOptions.OnlyOnFaulted);
Check("action runner returns without waiting for child processes",
      actionReturned && actionTask.Result == 0, $"returned={actionReturned}");

string captureScript = Path.Combine(root, "capture.ps1");
File.WriteAllText(captureScript, "Write-Output '{\"ok\":true}'\n");
var captureTask = PowerShellRunner.RunCaptureAsync(captureScript);
bool captureReturned = captureTask.Wait(TimeSpan.FromSeconds(3));
Check("capture runner still captures status output",
      captureReturned && captureTask.Result.ExitCode == 0 &&
      captureTask.Result.Stdout.Contains("\"ok\":true"), $"returned={captureReturned}");

string? repoRoot = RootFinder.FindRoot(AppContext.BaseDirectory, 10);
string iconPath = repoRoot is null ? "" : Path.Combine(repoRoot, "src", "JarvisLauncher", "jarvis.ico");
byte[]? iconBytes = File.Exists(iconPath) ? File.ReadAllBytes(iconPath) : null;
int[] iconWidths = { 16, 24, 32, 48, 0 };  // 256 px is encoded as width byte 0
bool iconHeaderOk = iconBytes is not null && iconBytes.Length > 86 &&
    iconBytes[0] == 0 && iconBytes[1] == 0 && iconBytes[2] == 1 && iconBytes[3] == 0 &&
    iconBytes[4] == 5 && iconBytes[5] == 0;
bool iconSizesOk = iconBytes is not null &&
    iconWidths.Select((width, i) => iconBytes[6 + i * 16] == (byte)width).All(ok => ok);
Check("blue circle icon has the five required sizes", iconHeaderOk && iconSizesOk,
      iconBytes is null ? "jarvis.ico missing" : $"bytes={iconBytes.Length}");

foreach (string dir in new[] { root, scriptOnly, localOnly, releaseDir, randomExeDir })
{
    try { Directory.Delete(dir, true); }
    catch (IOException) { }
}

Console.WriteLine($"{passed}/{passed + failed} passed");
return failed == 0 ? 0 : 1;
