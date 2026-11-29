"""Microphone + offline recognizer plumbing shared by listen.py and jarvis.py.

Vosk runs entirely on the CPU; nothing here touches the GPU or OBS's audio.
"""

from __future__ import annotations

import json
import math
import os

import sounddevice as sd
import vosk

SAMPLE_RATE = 16000
BLOCK_FRAMES = 4000  # 250 ms at 16 kHz

try:  # audioop is stdlib on 3.11 and C-speed; it disappears in 3.13.
    import audioop
except ImportError:  # pragma: no cover
    audioop = None


class SpeechError(RuntimeError):
    pass


def load_model(path: str) -> vosk.Model:
    if not os.path.isdir(path):
        name = os.path.basename(os.path.normpath(path))
        raise SpeechError(
            f"speech model not found at {path!r}. Download "
            f"https://alphacephei.com/vosk/models/{name}.zip "
            f"and unzip it into models/ as {name!r} "
            "(or point --model at it)."
        )
    vosk.SetLogLevel(-1)
    return vosk.Model(path)


def make_recognizer(model: vosk.Model, phrases: list[str] | None = None) -> vosk.KaldiRecognizer:
    """Grammar-constrained recognizer when `phrases` is given.

    Vosk then decodes only against those words plus [unk], which is the cheapest
    way to kill false triggers: anything else becomes silence or [unk].
    """
    if phrases:
        grammar = json.dumps([*phrases, "[unk]"])
        return vosk.KaldiRecognizer(model, SAMPLE_RATE, grammar)
    return vosk.KaldiRecognizer(model, SAMPLE_RATE)


def input_devices() -> list[tuple[int, dict]]:
    return [
        (index, info)
        for index, info in enumerate(sd.query_devices())
        if info["max_input_channels"] > 0
    ]


def describe_device(index: int) -> str:
    info = sd.query_devices(index)
    host = sd.query_hostapis(info["hostapi"])["name"]
    return f"[{index}] {info['name']} ({host}, {info['max_input_channels']} in, {int(info['default_samplerate'])} Hz)"


def list_devices() -> None:
    try:
        default_input = sd.default.device[0]
    except Exception:  # no audio backend at all
        default_input = None
    print("Input devices:")
    for index, info in input_devices():
        marker = "  <- default" if index == default_input else ""
        print("  " + describe_device(index) + marker)
    if not input_devices():
        print("  (none found)")


def resolve_device(spec) -> int:
    """None/'' -> system default, int -> index, str -> unique name substring."""
    if spec is None or spec == "":
        default = sd.default.device[0]
        if default is None or default < 0:
            raise SpeechError("no default input device; pick one with --device (see --list-devices)")
        return int(default)
    if isinstance(spec, int) or str(spec).isdigit():
        index = int(spec)
        if index < 0 or index >= len(sd.query_devices()):
            raise SpeechError(f"device {index} does not exist (see --list-devices)")
        if sd.query_devices(index)["max_input_channels"] < 1:
            raise SpeechError(f"device {index} has no inputs (see --list-devices)")
        return index
    needle = str(spec).lower()
    matches = [i for i, info in input_devices() if needle in info["name"].lower()]
    if not matches:
        raise SpeechError(f"no input device matching {spec!r} (see --list-devices)")
    if len(matches) > 1:
        names = ", ".join(describe_device(i) for i in matches)
        raise SpeechError(f"{spec!r} matches several devices: {names}")
    return matches[0]


def open_mic(device: int):
    """Open the mic at 16 kHz; fall back to its native rate if the driver refuses.

    Returns (stream, rate). Caller must close the stream.
    """
    try:
        stream = sd.RawInputStream(
            samplerate=SAMPLE_RATE, blocksize=BLOCK_FRAMES, dtype="int16",
            channels=1, device=device,
        )
        stream.start()
        return stream, SAMPLE_RATE
    except sd.PortAudioError as exc:
        native = int(sd.query_devices(device)["default_samplerate"])
        if native == SAMPLE_RATE:
            raise SpeechError(f"cannot open microphone: {exc}") from exc
        if audioop is None:
            raise SpeechError(
                f"microphone refused 16 kHz ({exc}) and resampling is unavailable"
            ) from exc
        try:
            stream = sd.RawInputStream(
                samplerate=native, blocksize=BLOCK_FRAMES, dtype="int16",
                channels=1, device=device,
            )
            stream.start()
        except sd.PortAudioError as exc2:
            raise SpeechError(f"cannot open microphone: {exc2}") from exc2
        return stream, native


def read_chunk(stream, rate: int) -> tuple[bytes, bool]:
    """One block of 16 kHz mono int16 PCM, resampled if the mic ran at another rate."""
    data, overflowed = stream.read(stream.blocksize)
    pcm = bytes(data)
    if rate != SAMPLE_RATE and audioop is not None:
        pcm, _ = audioop.ratecv(pcm, 2, 1, rate, SAMPLE_RATE, None)
    return pcm, overflowed


def rms(pcm: bytes) -> int:
    if not pcm:
        return 0
    if audioop is not None:
        return audioop.rms(pcm, 2)
    total = sum(int.from_bytes(pcm[i:i + 2], "little", signed=True) ** 2 for i in range(0, len(pcm) - 1, 2))
    return int(math.sqrt(total / (len(pcm) // 2)))


def dbfs(level: int) -> float:
    return 20 * math.log10(max(level, 1) / 32768)


def level_bar(level: int, width: int = 20) -> str:
    db = dbfs(level)
    filled = int(max(0.0, min(1.0, (db + 60) / 60)) * width)
    return "#" * filled + "." * (width - filled)


def result_text(raw: str) -> str:
    return json.loads(raw).get("text", "").strip()


def partial_text(raw: str) -> str:
    return json.loads(raw).get("partial", "").strip()
