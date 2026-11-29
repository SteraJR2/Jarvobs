using System;
using System.Diagnostics;
using System.Threading.Tasks;

namespace JarvisLauncher;

internal static class PowerShellRunner
{
    /// <summary>
    /// Fire-and-forget action. Deliberately does not create stdout/stderr pipes:
    /// a long-lived child started by the script (the hidden helper) can inherit
    /// those handles and keep them open even after PowerShell has exited.
    /// </summary>
    internal static async Task<int> RunActionAsync(string script, params string[] args)
    {
        using var proc = Start(script, args, captureOutput: false);
        await proc.WaitForExitAsync();
        return proc.ExitCode;
    }

    /// <summary>Status probe only. Its script does not spawn long-lived children.</summary>
    internal static async Task<(string Stdout, string Stderr, int ExitCode)> RunCaptureAsync(
        string script, params string[] args)
    {
        using var proc = Start(script, args, captureOutput: true);
        Task<string> stdoutTask = proc.StandardOutput.ReadToEndAsync();
        Task<string> stderrTask = proc.StandardError.ReadToEndAsync();
        await Task.WhenAll(stdoutTask, stderrTask);
        await proc.WaitForExitAsync();
        return (await stdoutTask, await stderrTask, proc.ExitCode);
    }

    private static Process Start(string script, string[] args, bool captureOutput)
    {
        var psi = new ProcessStartInfo("powershell.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = captureOutput,
            RedirectStandardError = captureOutput,
        };
        psi.ArgumentList.Add("-NoProfile");
        psi.ArgumentList.Add("-ExecutionPolicy");
        psi.ArgumentList.Add("Bypass");
        psi.ArgumentList.Add("-File");
        psi.ArgumentList.Add(script);
        foreach (string arg in args) psi.ArgumentList.Add(arg);
        return Process.Start(psi) ?? throw new InvalidOperationException("powershell could not start");
    }
}
