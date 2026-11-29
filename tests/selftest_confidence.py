"""Regression: the code fallback for min_confidence matches config.json (0.7).

    python tests/selftest_confidence.py

Uses a generated silent wav, so no model files, TTS voice or OBS are needed.
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, HERE)

import jarvis  # noqa: E402
from selftest_trigger import run_main_result, write_config  # noqa: E402

checks: list[tuple[bool, str, str]] = []


def check(name: str, ok: bool, detail: str = "") -> None:
    checks.append((ok, name, detail))
    print(("PASS  " if ok else "FAIL  ") + name + (f"  [{detail}]" if detail and not ok else ""))


def silent_wav(path: str) -> str:
    with wave.open(path, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(16000)
        wav.writeframes(b"\x00\x00" * 16000)
    return path


def main() -> int:
    workdir = tempfile.mkdtemp(prefix="jarvis-confidence-")
    config_path = os.path.join(workdir, "config.json")
    log_path = os.path.join(workdir, "heard.log")
    write_config(config_path, log_path)
    with open(config_path, encoding="utf-8") as fh:
        config = json.load(fh)
    del config["min_confidence"]  # exercise the code fallback, not the config value
    with open(config_path, "w", encoding="utf-8") as fh:
        json.dump(config, fh)

    _, out = run_main_result([
        "--config", config_path, "--wav", silent_wav(os.path.join(workdir, "silent.wav")),
    ])
    check("code fallback min_confidence is 0.7", "Confidence: min 0.7" in out, repr(out[:400]))

    shipped = jarvis.load_config(os.path.join(ROOT, "config.json")).get("min_confidence")
    check("shipped config uses the same 0.7", shipped == 0.7, repr(shipped))

    failed = [name for ok, name, _ in checks if not ok]
    print(f"\n{len(checks) - len(failed)}/{len(checks)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
