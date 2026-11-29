# Jarvis replay clip

Saves the OBS replay buffer when you say a trigger phrase into the mic.
Runs outside OBS, talks to it over obs-websocket, recognizes speech offline on
the CPU (Vosk). Nothing is sent to the cloud, nothing uses the GPU.

Trigger: **"gennaro clippa"** (Italian).

## Setup (already done on this machine)

```powershell
python -m pip install -r requirements.txt
```

Models live in `models/`:

- `vosk-model-small-it-0.22` — active, Italian (49 MB)
- `vosk-model-small-en-us-0.15` — kept for the English phrase (41 MB)

## Step 1 — save a clip from the command line

Needs OBS running with *Tools → WebSocket Server Settings → Enable WebSocket server*.

```powershell
python save_clip.py
```

Prints `Clip saved.` or OBS's reason for refusing. The password is read from OBS's
own config; override with `--password` or `OBS_WS_PASSWORD`.

## Step 2 — see what the mic hears

```powershell
python listen.py --list-devices   # pick a mic
python listen.py                  # default mic
python listen.py --device 38      # e.g. the WASAPI entry for the Yeti
python listen.py --no-partials    # only finished phrases
```

Prints the live level bar and every finished phrase. No OBS calls, no triggering.

## Step 3 — say the phrase, get a clip

```powershell
python jarvis.py
python jarvis.py --device 38
```

It listens only while the replay buffer is running (it polls OBS every 2 s), fires at
most once per 10 s, plays a two-tone beep on success and a low buzz on failure, and
appends everything it heard to `heard.log`.

Test without a microphone (feeds a synthesized wav through the real pipeline):

```powershell
powershell -File tests\make_tts.ps1 -Text "gennaro clippa" -Out "$env:TEMP\tts.wav"
python jarvis.py --wav "$env:TEMP\tts.wav" --wav-repeat 3
```

## Why the config has `trigger` and `decoys`

The Italian model's vocabulary has no word **clippa**; the closest is **clip**. Saying
"gennaro clippa" decodes as `gennaro clip`, and a grammar containing `clippa` silently
drops the word (leaving only `gennaro`). So:

- `phrase` — what you say, used in messages and the log.
- `trigger` — decoded word sequences that actually fire a clip.
- `decoys` — decoded but never fired.

Decoys exist because a grammar with a single path has no way to say "that was a
different phrase": every input is bent onto the allowed words. With only
`gennaro clip` in the grammar, "jarvis clip that" decoded as `gennaro clip` and fired.
Adding the lookalikes as extra paths gives the decoder an honest choice, and it takes
it — measured with an Italian voice:

| said | grammar `[gennaro clip]` | grammar + decoys |
|---|---|---|
| gennaro clippa | `gennaro clip` → fires | `gennaro clip` → fires |
| jarvis clip | `gennaro clip` → fires | `jarvis clip` → decoy |
| jarvis clip that | `gennaro clip` → fires | `jarvis clip` → decoy |
| service clip | `clip` | `service clip` → decoy |

If some other phrase starts saving clips, add what the log says it heard to `decoys`
and restart. The log marks these as `result=decoy ...`.

To switch to English instead, set `model_path` to `models/vosk-model-small-en-us-0.15`,
`phrase` to `jarvis clip that`, `trigger` to `["jarvis clip that"]`, and empty `decoys`.

## Files

| File | Purpose |
|---|---|
| `obs_ws.py` | obs-websocket v5 client (stdlib only) |
| `save_clip.py` | step 1 CLI |
| `speech.py` | mic + Vosk plumbing shared by the steps |
| `listen.py` | step 2 text printer |
| `jarvis.py` | step 3 trigger loop |
| `config.json` | model, phrase, grammar, cooldown, device, log |
| `heard.log` | created by step 3 |
| `tests/` | self-tests that need no OBS and no microphone |
