using System;

namespace JarvisLauncher;

internal sealed class ActionGate
{
    private readonly object _lock = new();
    private bool _busy;

    public bool IsBusy
    {
        get { lock (_lock) { return _busy; } }
    }

    public bool TryBegin()
    {
        lock (_lock)
        {
            if (_busy) return false;
            _busy = true;
            return true;
        }
    }

    public void End()
    {
        lock (_lock) { _busy = false; }
    }
}
