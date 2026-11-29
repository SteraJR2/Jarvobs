# Jarvis replay clip

Saves the OBS replay buffer when you say a two-stage trigger into the microphone.
Either **"gennaro"** or **"jarvis"** arms a 3-second window for **"clip"**, so
"gennaro clippa", "jarvis clip" and "jarvis clip that" all save one clip.

The helper runs outside OBS, talks to it over obs-websocket v5, and recognizes
speech offline on the CPU with Vosk. Nothing is sent to the cloud and no GPU is
used. Incoming speech is never stored: the log only records matches, decoys,
cooldown suppressions and near-misses, each with its confidence.

## Requirements

- Windows 10/11, Python 3.11 (3.13 should work but is untested).
- OBS Studio with the obs-websocket v5 plugin (built into OBS 28+).
- A working microphone. Anything that can run Vosk's small model on a CPU core.

## Install from a release

1. Download `Jarvobs-v0.1.0-win-x64.zip` and its `.sha256` file from the GitHub
   Release. Check the hash before running anything:

   ```powershell
   (Get-FileHash .\Jarvobs-v0.1.0-win-x64.zip -Algorithm SHA256).Hash
   ```

   Compare it with the hash in the `.sha256` file. Do not continue if it differs.
2. Extract the zip to a normal user folder (for example `Documents\Jarvobs`),
   not into Program Files, the repo, or a folder managed by another app. Keep
   `JarvisLauncher.exe` beside `jarvis.ps1` and `config.example.json`; the exe
   looks for that pair when it starts.
3. Install Python 3.11 (the version tested here). Python 3.13 may work but has
   not been tested. Create a virtual environment inside the extracted folder and
   install the pinned requirements:

   ```powershell
   python -m venv .venv
   .\.venv\Scripts\python.exe -m pip install -r requirements.txt
   ```
4. Download the Vosk model for the language configured in `config.json`. The
   shipped config uses the Italian model:

   ```powershell
   mkdir models
   Invoke-WebRequest https://alphacephei.com/vosk/models/vosk-model-small-it-0.22.zip -OutFile models\it.zip
   Expand-Archive models\it.zip models\
   Remove-Item models\it.zip
   ```

   If you change `model_path` to another model, use the matching URL
   `https://alphacephei.com/vosk/models/<model folder name>.zip`.
5. Copy `config.example.json` to `config.local.json` and fill in your own
   `obs_exe`, `obs_workdir`, `clip_dir`, `pythonw`, log and PID paths. Point
   `pythonw` at the venv's `.\.venv\Scripts\pythonw.exe`. Paths may contain
   spaces. Never put the websocket password in a tracked file.
6. Enable the OBS WebSocket server as described in **OBS settings (once)** below.
7. Run `JarvisLauncher.exe` from the extracted folder. The exe is **unsigned**:
   Windows SmartScreen may warn on first run. Only run it if the hash matched
   the published value and the file came from the release page.

## Accuracy

The self-tests use synthetic speech (and silent wavs) to check wiring, matching
and cooldowns. They do **not** measure recognition with real voices, and
false-trigger rates have not been measured in a real room. Start with
`min_confidence` at 0.7. If real phrases are missed, lower it in
`config.local.json` (for example to 0.6) and re-test; if unrelated speech fires,
raise it toward 0.8. `python jarvis.py --debug` shows word confidences on the
console without writing full transcripts to disk.

## Setup

```powershell
cd <this folder>
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
copy config.example.json config.local.json
```

## OBS settings (once)

1. In OBS: **Tools → WebSocket Server Settings** → enable the WebSocket server.
   Note the port (4455 by default) and the password. The helper reads both from
   OBS's own config automatically; you can override them with `OBS_WS_HOST`,
   `OBS_WS_PORT`, `OBS_WS_PASSWORD` or command-line flags.
2. In **Settings → Output → Replay Buffer**, set the buffer duration/size and the
   recording format. Clips go to whatever folder OBS is configured to use.
3. `jarvis.bat` starts OBS with `--startreplaybuffer`, so the buffer starts with
   it. If OBS is already running, the launcher leaves it alone; the helper then
   checks `GetReplayBufferStatus` over obs-websocket and calls
   `StartReplayBuffer` if it is stopped. That auto-start is printed to the
   console and recorded in `heard.log` as `result=replay buffer auto-started`.

Edit `config.local.json` and fill in your own paths:

| Key | Meaning |
|---|---|
| `obs_exe` | Full path to `obs64.exe` |
| `obs_workdir` | Its folder (`bin\64bit`); OBS must start from there |
| `pythonw` | Full path to `pythonw.exe` (hidden, no console) |
| `clip_dir` | Your replay-buffer folder, for reference only |
| `launcher_stdout` / `launcher_stderr` | `.log` files for the hidden helper's output |
| `pid_path` | PID file used by `stop_jarvis.bat` |
| `obs_pid_path` | PID file for OBS started by the launcher exe (`obs.pid` by default) |
| `obs_wait_seconds` | Integer 5-300 seconds to wait for the websocket server (default 60) |
| `device` | Microphone index or name substring; `null` means system default |

`config.local.json` is untracked. Paths may contain spaces; an absolute
`pid_path` is used as-is. The launcher rejects a non-integer or out-of-range
`obs_wait_seconds` and any stdout/stderr name not ending in `.log`, so bad
values cannot inject extra arguments or create a tracked transcript.

Never put the websocket password in a tracked file; the app reads it from OBS's
config or `OBS_WS_PASSWORD` and redacts it from error lines and logs.

### Download the speech model

The Vosk models are **not** in this repository (models total ~160 MB). Download
and unzip the Italian small model:

```powershell
mkdir models
Invoke-WebRequest https://alphacephei.com/vosk/models/vosk-model-small-it-0.22.zip -OutFile models\it.zip
Expand-Archive models\it.zip models\
Rename-Item models\vosk-model-small-it-0.22 -NewName vosk-model-small-it-0.22  # if needed
Remove-Item models\it.zip
```

Optional English model, if you switch `model_path` in `config.json`:

```powershell
Invoke-WebRequest https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip -OutFile models\en.zip
Expand-Archive models\en.zip models\
Remove-Item models\en.zip
```

If a model is missing, the error names the configured model (the last folder in
`model_path`) and points to its matching
`https://alphacephei.com/vosk/models/<name>.zip` download — including when you
change `model_path` to a different model.

Both models are licensed **Apache 2.0** (as listed on the
[Vosk models page](https://alphacephei.com/vosk/models)); no separate license
file is shipped inside the archives. The models are third-party data, not
covered by this repository's MIT license.

## Run and stop

```powershell
jarvis.bat          # starts OBS with --startreplaybuffer + hidden helper
stop_jarvis.bat     # stops only the helper, leaves OBS running
```

`jarvis.bat` is a one-line wrapper that runs
`powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0jarvis.ps1" %*`.
`-ExecutionPolicy Bypass` applies only to that PowerShell process so the local
script can run even if the machine blocks unsigned scripts; nothing is installed
or changed permanently. `stop_jarvis.bat` uses the same invocation for
`stop_jarvis.ps1` and accepts no arguments.

The launcher refuses to start a second OBS or a second helper. A PID file is
only trusted when the process is still Python, its command line contains
`jarvis.py`, and its start time matches the file; `stop_jarvis.bat` applies the
same check before stopping anything and never touches OBS. The Windows launcher
exe records OBS's PID and start time in `obs.pid` only when it starts OBS
itself; its Quit button closes only that instance. The helper waits up
to 60 seconds for the websocket server, then keeps retrying while listening.
Its console output goes to the `.log` files named in `config.local.json`.

For interactive use or debugging:

```powershell
python jarvis.py --list-devices
python jarvis.py --debug                 # print every recognition + confidence
python jarvis.py --device 38             # pick a microphone by index
python jarvis.py --wav "$env:TEMP\tts.wav" --wav-repeat 3
```

## Build the launcher exe

```powershell
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
dotnet publish src/JarvisLauncher/JarvisLauncher.csproj -c Release -r win-x64 `
  --self-contained true -p:PublishSingleFile=true -o publish
```

Run `publish/JarvisLauncher.exe`. It has **Start Jarvis + OBS** and **Quit Jarvis
+ OBS** buttons and a status line refreshed every 3 seconds. You can add a
shortcut to that exe in Startup yourself; the app does not register one.

At startup the exe walks upward from its own folder, at most five levels, and
accepts only a folder containing both `jarvis.ps1` and `config.example.json`.
That folder is the repo root, and `config.local.json` is read from there; a
`config.local.json` found above that boundary is never trusted. If no root is
found, both buttons stay disabled. `publish/` is ignored by git, so no exe or
local config is committed.

Quit closes only the OBS instance this launcher started, verified by PID and
start time in `obs.pid`. An OBS that was not started by this launcher is left
running. Before closing its own OBS, Quit stops only the replay buffer and waits
up to 5 seconds for it to become inactive, so OBS should not ask you to confirm
the buffer. The buffer-stop command caps connect, requests and polling at about
9 seconds total, and Quit allows 15 seconds for it before closing OBS. If OBS is
recording or streaming, the buffer is left alone and OBS's own prompt remains.
If OBS ignores the close request, the launcher waits up to 10 seconds and asks
before force-killing it. If the helper PID belongs to another process, Quit
leaves it untouched and reports a partial failure instead of claiming success.
Buffer stop uses the configured obs-websocket endpoint and assumes a single OBS
instance: with multiple instances, that endpoint may belong to a different OBS,
so do not rely on automatic buffer stop in that setup. The `.bat` files remain
available and keep their original behavior.

The blue-circle icon is embedded in the exe at build time; no separate icon file
is needed beside it. The exe is **unsigned**; Windows SmartScreen may warn on
first run.

## Build and verify a release

From a clean tree, with no local secrets in tracked files:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-release.ps1
powershell -ExecutionPolicy Bypass -File scripts\verify-release.ps1 -Zip .\dist\Jarvobs-v0.1.0-win-x64.zip
```

`build-release.ps1` refuses a dirty tree, publishes the self-contained single-file
exe with deterministic build flags, copies only the allowlisted files into
`dist/Jarvobs-v0.1.0-win-x64/`, zips them and writes the `.sha256` file. Python
3.11 must be on `PATH` for `verify-release.ps1`: its status smoke test calls
`python jarvis.py --status-json`. The venv is not needed for that step. If you
have extra private terms to scan for, put them one per line in an untracked
`release-scan-terms.local.txt` and pass `-TermsFile` to the verify script. The
script reports only match counts and file names, never the term text. Nothing is
pushed, tagged or uploaded.

## Config (tracked `config.json`)

| Key | Meaning |
|---|---|
| `model_path` | Model folder, relative to this repo |
| `phrase` | Display name of the spoken phrase |
| `wake_word` / `command` | One or more decoded wake words for stage 1 (`["gennaro", "jarvis"]`), plus the stage 2 command (`clip`) |
| `command_window_seconds` | Time allowed between wake and command (default 3) |
| `min_confidence` | Minimum Vosk word confidence (default 0.7) |
| `trigger` | Extra decoded spellings added to the Vosk grammar; firing is decided by `wake_word` + `command` |
| `decoys` | Decoded but never fired; currently only `service clip` |
| `cooldown_seconds` | Minimum gap between clips (default 10) |
| `device` | Microphone; overridden by `config.local.json` |
| `log_path` | Log path (`heard.log`, ignored by git) |

The Italian small model has no word "clippa"; it decodes "gennaro clippa" as
`gennaro clip`. That is why the trigger words differ from the phrase you say.
Grammar-constrained decoding limits the recognizer to both wake words, their
combinations with the command, the `trigger` spellings and the decoys;
everything else becomes `[unk]` and is discarded.

**All three phrases work:** "gennaro clippa", "jarvis clip" and
"jarvis clip that" each save a clip. They share the same 3-second window and
10-second cooldown, so a second phrase spoken within 10 seconds is suppressed.
`service clip` is the only decoy and is decoded but never fired. A save is
logged as `heard=... result=saved` in `heard.log`.

`config.json` is tracked and holds these portable defaults; `config.example.json`
is only a template for the untracked local paths. Design notes under
`docs/superpowers/` are local, ignored files and are not part of the release.

## Tune false triggers

```powershell
python tests\tune_false_triggers.py
```

It synthesizes Italian (and one English-accented) TTS phrases, decodes them with
the real grammar, and prints the text, confidence and decision. It finishes with
counts of **false triggers** (non-target phrases that fired) and **misses**
(target phrases that did not). Both should be zero.

While gaming, count events in `heard.log`:

```powershell
(Select-String heard.log -Pattern 'result=saved').Count      # real saves
(Select-String heard.log -Pattern 'result=decoy').Count      # ignored lookalikes
(Select-String heard.log -Pattern 'result=near-miss').Count  # near misses
(Select-String heard.log -Pattern 'result=cooldown').Count   # suppressed repeats
```

- Something else keeps saving clips: add the exact `heard=` text to `decoys`.
- Your phrase is missed: check the `heard=` line. If the wake word or command
  decoded differently, change `wake_word`/`command` and add that spelling to
  `trigger` so the grammar accepts it; if confidence is low, lower
  `min_confidence` (e.g. 0.6). Adding a phrase to `trigger` alone does **not**
  make it fire.
- `jarvis.py --debug` prints every finalized recognition with word confidences
  to the console only. It never writes a full transcript to disk.

## Tests

```powershell
python tests\selftest_ws.py          # obs-websocket client, no OBS needed
python tests\selftest_trigger.py     # matcher, cooldown, fake-OBS wav runs
python tests\selftest_skip_handling.py   # fresh-clone skips when models/ is absent
python tests\selftest_model_error.py     # missing-model error names the model
python tests\selftest_confidence.py      # fallback threshold matches config.json
powershell -ExecutionPolicy Bypass -File tests\selftest_launcher.ps1
```

`selftest_trigger.py` skips its four model-dependent checks when
`models/vosk-model-small-it-0.22` is absent, so a fresh clone still passes with
a clear `SKIP` reason; install the model to run those checks.

## Troubleshooting

- **"OBS not reachable yet"** — the WebSocket server is off, the port/password
  is wrong, or OBS is still starting. The helper retries automatically.
- **No clips saved** — the helper starts the replay buffer once at startup if
  OBS left it stopped; if it stops later, restart it in OBS. The helper only
  listens while it is active. Also check that you said one of the three
  working phrases (see above), that the 10-second cooldown has elapsed, and
  check the Output settings and clip folder.
- **Wrong microphone** — run `python jarvis.py --list-devices` and set `device`
  in `config.local.json`.
- **"(audio overflow)"** — the CPU is overloaded; close other CPU-heavy tasks.
- **Everything decodes as `[unk]`** — speak closer to the mic, or check that
  the model folder matches `model_path`.
- **No beep** — the beep plays through the PC speakers; check the volume or the
  console line if the system sound device is unavailable.

## License

MIT — see `LICENSE`. The downloaded Vosk models are Apache 2.0 (see above).
