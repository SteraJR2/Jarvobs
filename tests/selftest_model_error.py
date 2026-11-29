"""Regression: a missing speech model error names the configured model.

    python tests/selftest_model_error.py

No model files or OBS are needed: the model path points at a name that is
deliberately absent, so the CLI fails before it touches audio or OBS.
"""

from __future__ import annotations

import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, HERE)

from selftest_trigger import run_main_result, write_config  # noqa: E402


def main() -> int:
    workdir = tempfile.mkdtemp(prefix="jarvis-missing-model-")
    config_path = os.path.join(workdir, "config.json")
    log_path = os.path.join(workdir, "heard.log")
    write_config(config_path, log_path)
    with open(config_path, encoding="utf-8") as fh:
        config = json.load(fh)
    name = "vosk-model-small-it-0.22-not-installed"
    config["model_path"] = os.path.join("models", name)
    with open(config_path, "w", encoding="utf-8") as fh:
        json.dump(config, fh)

    rc, out = run_main_result([
        "--config", config_path, "--wav", os.path.join(workdir, "missing.wav"),
    ])
    ok = (rc == 1
          and name in out
          and f"https://alphacephei.com/vosk/models/{name}.zip" in out
          and "vosk-model-small-en-us-0.15.zip" not in out)
    print(("PASS  " if ok else "FAIL  ") + "missing model error names configured model and URL")
    if not ok:
        print(f"       rc={rc} out={out!r}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
