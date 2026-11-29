# Single source of truth for the files shipped in a Jarvis release.

function Get-ReleaseAllowlist {
    return @(
        'JarvisLauncher.exe', 'jarvis.ps1', 'stop_jarvis.ps1', 'jarvis-common.ps1',
        'jarvis-status.ps1', 'jarvis.py', 'listen.py', 'obs_ws.py', 'speech.py',
        'save_clip.py', 'requirements.txt', 'config.example.json', 'config.json',
        'README.md', 'LICENSE', 'jarvis.bat', 'stop_jarvis.bat', 'BUILD_INFO.txt',
        'DOTNET-LICENSE.txt', 'DOTNET-THIRD-PARTY-NOTICES.txt'
    )
}
