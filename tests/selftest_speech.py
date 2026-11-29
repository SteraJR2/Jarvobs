"""Model + decoder smoke test with synthesized speech (no microphone needed).

    powershell -File tests/make_tts.ps1 -Text "jarvis clip that" -Out out.wav
    python tests/selftest_speech.py out.wav

Feeds the wav through the same helpers listen.py uses, once with full-vocabulary
decoding and once with the trigger-word grammar, and prints both transcripts.
"""

from __future__ import annotations

import os
import sys
import wave

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

import speech  # noqa: E402

MODEL = os.path.join(ROOT, "models", "vosk-model-small-en-us-0.15")


def transcribe(model, wav_path: str, phrases: list[str] | None = None) -> str:
    recognizer = speech.make_recognizer(model, phrases)
    with wave.open(wav_path, "rb") as wav:
        if wav.getframerate() != speech.SAMPLE_RATE or wav.getnchannels() != 1:
            raise SystemExit(
                f"{wav_path} must be 16 kHz mono, got {wav.getframerate()} Hz / "
                f"{wav.getnchannels()} channels"
            )
        while True:
            chunk = wav.readframes(speech.BLOCK_FRAMES)
            if not chunk:
                break
            recognizer.AcceptWaveform(chunk)
    return speech.result_text(recognizer.FinalResult())


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    wav_path = sys.argv[1]
    model = speech.load_model(MODEL)

    plain = transcribe(model, wav_path)
    constrained = transcribe(model, wav_path, phrases=["jarvis clip that"])

    print(f"full vocabulary : {plain!r}")
    print(f"trigger grammar : {constrained!r}")

    def squeeze(text: str) -> str:
        words = text.lower().split()
        return " ".join(w for i, w in enumerate(words) if i == 0 or w != words[i - 1])

    ok = "jarvis" in plain.lower() and "clip" in plain.lower()
    ok = ok and squeeze(constrained) == "jarvis clip that"
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
