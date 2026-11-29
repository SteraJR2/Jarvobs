"""Step 2: microphone -> offline recognizer -> console text.

No OBS, no triggering. Speak normally and watch what the model actually hears;
this is the tuning tool. Ctrl+C to stop.

    python listen.py --list-devices
    python listen.py
    python listen.py --device 2 --no-partials
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from datetime import datetime

import speech

ROOT = os.path.dirname(os.path.abspath(__file__))


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Print what the mic hears.")
    parser.add_argument("--config", default=os.path.join(ROOT, "config.json"))
    parser.add_argument("--model", help="path to a Vosk model directory")
    parser.add_argument("--device", help="input device index or part of its name")
    parser.add_argument("--list-devices", action="store_true", help="show inputs and exit")
    parser.add_argument("--no-partials", action="store_true",
                        help="only print finished phrases, not the live guess")
    return parser.parse_args(argv)


def load_config(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except OSError:
        return {}


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.list_devices:
        speech.list_devices()
        return 0

    config = load_config(args.config)
    model_path = args.model or config.get("model_path") or "models/vosk-model-small-en-us-0.15"
    if not os.path.isabs(model_path):
        model_path = os.path.join(ROOT, model_path)

    try:
        device = speech.resolve_device(args.device if args.device is not None else config.get("device"))
        print(f"Microphone: {speech.describe_device(device)}")
        print(f"Model     : {model_path}")
        print("Loading model...", end="", flush=True)
        model = speech.load_model(model_path)
        recognizer = speech.make_recognizer(model)
        print(" ready.\n")
        print("Listening. Speak, and I will print what I hear. Ctrl+C to stop.\n")
    except speech.SpeechError as exc:
        print(f"Error: {exc}")
        return 1

    status_len = 0

    def clear_status() -> None:
        nonlocal status_len
        if status_len:
            print("\r" + " " * status_len + "\r", end="", flush=True)
            status_len = 0

    def show_status(level: int, partial: str) -> None:
        nonlocal status_len
        line = f"mic [{speech.level_bar(level)}] {speech.dbfs(level):5.1f} dB  {partial}"
        line = line[:120]
        print("\r" + line.ljust(status_len), end="", flush=True)
        status_len = max(status_len, len(line))

    try:
        stream, rate = speech.open_mic(device)
    except speech.SpeechError as exc:
        print(f"Error: {exc}")
        return 1

    started = time.monotonic()
    silent_since = started
    heard_anything = False
    try:
        with stream:
            while True:
                pcm, overflowed = speech.read_chunk(stream, rate)
                if overflowed:
                    print("\n(audio overflow: the recognizer fell behind)")
                level = speech.rms(pcm)

                if recognizer.AcceptWaveform(pcm):
                    text = speech.result_text(recognizer.Result())
                    clear_status()
                    if text:
                        heard_anything = True
                        print(f"{datetime.now():%H:%M:%S}  \"{text}\"")
                elif not args.no_partials:
                    show_status(level, speech.partial_text(recognizer.PartialResult()))

                if level > 200:
                    silent_since = time.monotonic()
                elif not heard_anything and time.monotonic() - silent_since > 5:
                    clear_status()
                    print(
                        "Nothing on the mic for 5 s. Check the device (--list-devices), "
                        "the Windows input level, and that the mic is not muted."
                    )
                    silent_since = time.monotonic() + 3600  # say it once
    except KeyboardInterrupt:
        clear_status()
        print("Stopped.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
