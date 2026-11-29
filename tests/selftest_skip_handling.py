"""Regression: model-dependent tests skip cleanly when models/ is absent.

    python tests/selftest_skip_handling.py

No model files are removed: the harness points the test module at a directory
that does not exist, so a fresh clone can be simulated safely.
"""

from __future__ import annotations

import contextlib
import io
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, HERE)

import selftest_trigger as t  # noqa: E402

MODEL_TEST_COUNT = 4
REAL_MODEL_DIR = os.path.join(ROOT, "models", "vosk-model-small-it-0.22")
checks: list[tuple[bool, str, str]] = []


def check(name: str, ok: bool, detail: str = "") -> None:
    checks.append((ok, name, detail))
    print(("PASS  " if ok else "FAIL  ") + name + (f"  [{detail}]" if detail and not ok else ""))


def run_suite(model_dir: str) -> tuple[int, str, int, int]:
    original = t.MODEL_DIR
    t.MODEL_DIR = model_dir
    t.results.clear()
    t.skipped.clear()
    output = io.StringIO()
    rc = 0
    try:
        with contextlib.redirect_stdout(output):
            t.main()
    except SystemExit as exc:
        rc = int(exc.code or 0)
    finally:
        t.MODEL_DIR = original
    return rc, output.getvalue(), len(t.results), len(t.skipped)


def main() -> int:
    missing = os.path.join(tempfile.mkdtemp(prefix="jarvis-no-models-"), "vosk-model-small-it-0.22")
    rc, out, ran, skipped = run_suite(missing)
    ok = (rc == 0
          and skipped == MODEL_TEST_COUNT
          and out.count("SKIP  ") == MODEL_TEST_COUNT
          and "43/43 passed, 4 skipped" in out
          and ran == 43
          and all("model" in reason.lower() for _, reason in t.skipped))
    check("missing models skip four tests with a clear reason", ok,
          f"rc={rc} ran={ran} skipped={skipped} tail={out[-240:]!r}")

    if os.path.isdir(REAL_MODEL_DIR):
        rc, out, ran, skipped = run_suite(REAL_MODEL_DIR)
        ok = rc == 0 and skipped == 0 and ran == 47 and "47/47 passed" in out and "skipped" not in out
        check("model present runs every test normally", ok,
              f"rc={rc} ran={ran} skipped={skipped} tail={out[-240:]!r}")
    else:
        print("SKIP  model present runs every test normally  [models/ not installed here]")

    failed = [name for ok, name, _ in checks if not ok]
    print(f"\n{len(checks) - len(failed)}/{len(checks)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
