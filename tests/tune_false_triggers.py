"""Measure false triggers and misses with synthetic Italian speech.

    python tests/tune_false_triggers.py

Reads the same config as jarvis.py and prints what each phrase decodes to, the
weakest word confidence, and whether it would fire. No microphone needed.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)

import jarvis  # noqa: E402
import speech  # noqa: E402
from vosk import KaldiRecognizer  # noqa: E402

VOICE = "Microsoft Elsa Desktop"
CASES = [
    ("target: gennaro clippa", "gennaro clippa", True, VOICE),
    ("target: gennaro clip", "gennaro clip", True, VOICE),
    ("target, English accent", "gennaro clippa", True, "Microsoft Zira Desktop"),
    ("wake only", "gennaro", False, VOICE),
    ("command only", "clip", False, VOICE),
    ("old English phrase", "jarvis clip that", False, VOICE),
    ("old English short", "jarvis clip", False, VOICE),
    ("service clip", "service clip", False, VOICE),
    ("unrelated Italian", "ciao come stai oggi", False, VOICE),
]


class Clock:
    def __init__(self) -> None:
        self.now = 0.0

    def __call__(self) -> float:
        return self.now


def ensure_wav(text: str, index: int, voice: str) -> str:
    wav = os.path.join(os.environ.get("TEMP", "."),
                       f"jarvis-tune-{index}-{voice.replace(' ', '')}.wav")
    if not os.path.exists(wav):
        subprocess.run(
            ["powershell", "-ExecutionPolicy", "Bypass", "-File",
             os.path.join(HERE, "make_tts.ps1"), "-Text", text,
             "-Out", wav, "-Voice", voice],
            check=True, capture_output=True, text=True,
        )
    return wav


def decode(recognizer: KaldiRecognizer, wav_path: str) -> tuple[str, float]:
    recognizer.Reset()
    with wave.open(wav_path, "rb") as wav:
        while True:
            chunk = wav.readframes(speech.BLOCK_FRAMES)
            if not chunk:
                break
            recognizer.AcceptWaveform(chunk)
    data = json.loads(recognizer.FinalResult())
    words = data.get("result", [])
    conf = min((float(word.get("conf", 1.0)) for word in words), default=1.0)
    return data.get("text", ""), conf


def main() -> int:
    config = jarvis.load_config(os.path.join(ROOT, "config.json"))
    model_path = config.get("model_path") or "models/vosk-model-small-it-0.22"
    if not os.path.isabs(model_path):
        model_path = os.path.join(ROOT, model_path)
    wake = config.get("wake_word") or "gennaro"
    command = config.get("command") or "clip"
    trigger_phrases = config.get("trigger") or [f"{wake} {command}"]
    decoys = config.get("decoys") or []
    grammar = config.get("grammar") or list(dict.fromkeys(
        [wake, command, f"{wake} {command}", *trigger_phrases, *decoys]
    ))
    recognizer = KaldiRecognizer(speech.load_model(model_path), speech.SAMPLE_RATE,
                                 json.dumps([*grammar, "[unk]"]))
    recognizer.SetWords(True)

    threshold = float(config.get("min_confidence", 0.5))
    print(f"grammar: {grammar}")
    print(f"threshold: {threshold:g}\n")
    false_triggers: list[str] = []
    misses: list[str] = []

    for index, (label, text, should_fire, voice) in enumerate(CASES):
        heard, conf = decode(recognizer, ensure_wav(text, index, voice))
        clock = Clock()
        trigger = jarvis.TwoStageTrigger(
            wake, command, float(config.get("command_window_seconds", 3)),
            float(config.get("cooldown_seconds", 10)), threshold, decoys, clock=clock,
        )
        decision = trigger.feed(jarvis.Recognition(heard, conf))
        print(f"{label:24} said={text!r:24} heard={heard!r:20} "
              f"conf={conf:.2f} -> {decision.reason}")
        if decision.matched and not should_fire:
            false_triggers.append(label)
        if should_fire and not decision.matched:
            misses.append(label)

    print(f"\nfalse triggers: {len(false_triggers)} {false_triggers}")
    print(f"misses:        {len(misses)} {misses}")
    return 1 if false_triggers or misses else 0


if __name__ == "__main__":
    sys.exit(main())
