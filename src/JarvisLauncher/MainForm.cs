using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace JarvisLauncher;

internal sealed class MainForm : Form
{
    private readonly Button _start = new();
    private readonly Button _quit = new();
    private readonly Label _status = new();
    private readonly System.Windows.Forms.Timer _timer = new();
    private readonly ActionGate _gate = new();
    private readonly string? _root;
    private bool _statusBusy;

    public MainForm()
    {
        Text = "Jarvis + OBS";
        ClientSize = new Size(440, 180);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;

        _start.Text = "Start Jarvis + OBS";
        _start.Location = new Point(16, 16);
        _start.Size = new Size(200, 36);
        _start.Click += Start_Click;

        _quit.Text = "Quit Jarvis + OBS";
        _quit.Location = new Point(16, 62);
        _quit.Size = new Size(200, 36);
        _quit.Click += Quit_Click;

        _status.Location = new Point(16, 116);
        _status.Size = new Size(408, 48);
        _status.Text = "Status: checking...";

        Controls.Add(_start);
        Controls.Add(_quit);
        Controls.Add(_status);

        _root = RootFinder.FindRoot(AppContext.BaseDirectory);
        if (_root is null)
        {
            _status.Text = "Status: repo root not found";
            _start.Enabled = false;
            _quit.Enabled = false;
            return;
        }

        _timer.Interval = 3000;
        _timer.Tick += Timer_Tick;
        _timer.Start();
        _ = RefreshStatusAsync();
    }

    private async void Timer_Tick(object? sender, EventArgs e) => await RefreshStatusAsync();

    private async void Start_Click(object? sender, EventArgs e) => await RunActionAsync(false);

    private async void Quit_Click(object? sender, EventArgs e) => await RunActionAsync(true);

    private async Task RunActionAsync(bool quit)
    {
        if (_root is null || !_gate.TryBegin()) return;
        _start.Enabled = false;
        _quit.Enabled = false;
        try
        {
            string script = Path.Combine(_root, quit ? "stop_jarvis.ps1" : "jarvis.ps1");
            string config = Path.Combine(_root, "config.local.json");
            string[] args = quit
                ? new[] { "-CloseObs", "-Config", config }
                : new[] { "-Config", config };
            var result = await RunPowerShellAsync(script, args);
            if (quit && result.ExitCode == 2)
            {
                var answer = MessageBox.Show(
                    "OBS did not close within 10 seconds. Force close it now?",
                    "Quit Jarvis + OBS", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (answer == DialogResult.Yes)
                {
                    await RunPowerShellAsync(script, "-CloseObs", "-ForceObs", "-Config", config);
                }
            }
        }
        catch (Exception)
        {
            // The status probe reports reality; no raw path or exception is shown.
        }
        finally
        {
            _gate.End();
            _start.Enabled = true;
            _quit.Enabled = true;
            await RefreshStatusAsync();
        }
    }

    private async Task RefreshStatusAsync()
    {
        if (_root is null || _statusBusy || _gate.IsBusy) return;
        _statusBusy = true;
        try
        {
            string script = Path.Combine(_root, "jarvis-status.ps1");
            var result = await RunPowerShellAsync(script);
            if (result.ExitCode != 0)
            {
                _status.Text = "Status: unavailable";
                return;
            }
            using var doc = JsonDocument.Parse(result.Stdout.Trim());
            JsonElement obj = doc.RootElement;
            bool obs = GetBool(obj, "obsRunning");
            bool owned = GetBool(obj, "obsOwned");
            bool helper = GetBool(obj, "helperRunning");
            bool ws = GetBool(obj, "websocketReachable");
            bool? buffer = GetNullableBool(obj, "replayBufferActive");
            string obsText = obs ? (owned ? "running (ours)" : "running") : "stopped";
            string helperText = helper ? "on" : "off";
            string wsText = ws ? "reachable" : "unreachable";
            string bufferText = buffer is null ? "unknown" : buffer.Value ? "on" : "off";
            _status.Text = $"Status: OBS {obsText} | helper {helperText} | WebSocket {wsText} | buffer {bufferText}";
        }
        catch (Exception)
        {
            _status.Text = "Status: unavailable";
        }
        finally
        {
            _statusBusy = false;
        }
    }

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

    private static async Task<(string Stdout, string Stderr, int ExitCode)> RunPowerShellAsync(
        string script, params string[] args)
    {
        var psi = new ProcessStartInfo("powershell.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        psi.ArgumentList.Add("-NoProfile");
        psi.ArgumentList.Add("-ExecutionPolicy");
        psi.ArgumentList.Add("Bypass");
        psi.ArgumentList.Add("-File");
        psi.ArgumentList.Add(script);
        foreach (string arg in args) psi.ArgumentList.Add(arg);

        using var proc = Process.Start(psi) ?? throw new InvalidOperationException("powershell could not start");
        Task<string> stdoutTask = proc.StandardOutput.ReadToEndAsync();
        Task<string> stderrTask = proc.StandardError.ReadToEndAsync();
        await Task.WhenAll(stdoutTask, stderrTask);
        await proc.WaitForExitAsync();
        return (await stdoutTask, await stderrTask, proc.ExitCode);
    }
}
