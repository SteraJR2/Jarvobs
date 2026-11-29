"""Tests for the step-3 trigger: matching, cooldown, and a full run against a
fake OBS with a synthesized Italian "gennaro clippa" wav.

    python tests/selftest_trigger.py
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
import types
from contextlib import redirect_stdout
from io import StringIO
from typing import Callable

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, HERE)

import jarvis  # noqa: E402
from selftest_ws import PASSWORD, MockOBS  # noqa: E402

results: list[tuple[bool, str]] = []
skipped: list[tuple[str, str]] = []
MODEL_DIR = os.path.join(ROOT, "models", "vosk-model-small-it-0.22")


def check(name: str, ok: bool, detail: str = "") -> None:
    results.append((ok, name))
    print(("PASS  " if ok else "FAIL  ") + name + (f"  [{detail}]" if detail and not ok else ""))


def skip(name: str, reason: str) -> None:
    skipped.append((name, reason))
    print(f"SKIP  {name}  [{reason}]")


def model_test(fn: Callable[[], None]) -> None:
    """Run a model-dependent test only when the configured model is installed."""
    if os.path.isdir(MODEL_DIR):
        fn()
    else:
        skip(fn.__name__,
             f"{MODEL_DIR} missing (models/ is git-ignored); "
             "download the Italian model to run this test")


class Clock:
    def __init__(self, start: float = 100.0):
        self.now = start

    def __call__(self) -> float:
        return self.now


def test_matching() -> None:
    phrases = ["gennaro clip"]
    cases = [
        ("gennaro clip", True),
        ("Gennaro clip!", True),
        ("e gennaro clip adesso", True),
        ("gennaro clip gennaro clip", True),
        ("gennaro", False),
        ("gennaro clipa", False),
        ("clip that", False),
        ("[unk]", False),
        ("", False),
    ]
    bad = [(text, want) for text, want in cases if bool(jarvis.find_phrase(text, phrases)) is not want]
    check("phrase matching", not bad, str(bad))

    longest = jarvis.find_phrase("jarvis clip that", ["jarvis clip", "jarvis clip that"])
    check("longest phrase wins", longest == "jarvis clip that", repr(longest))


def test_local_config_overlay() -> None:
    workdir = tempfile.mkdtemp(prefix="jarvis-config-")
    committed = os.path.join(workdir, "config.json")
    with open(committed, "w", encoding="utf-8") as fh:
        json.dump({"phrase": "gennaro clippa", "cooldown_seconds": 10,
                   "device": None, "model_path": "models/it"}, fh)
    with open(os.path.join(workdir, "config.local.json"), "w", encoding="utf-8") as fh:
        json.dump({"cooldown_seconds": 3, "device": "Yeti"}, fh)

    merged = jarvis.load_config(committed)
    ok = (merged["phrase"] == "gennaro clippa"
          and merged["cooldown_seconds"] == 3
          and merged["device"] == "Yeti"
          and merged["model_path"] == "models/it")
    check("local config overrides committed", ok, repr(merged))


def test_wait_for_obs_returns_when_server_is_up() -> None:
    with MockOBS(buffer_active=True) as mock:
        link = jarvis.ObsLink("127.0.0.1", mock.port, PASSWORD, timeout=1.0)
        ok = jarvis.wait_for_obs(link, 2.0, sleep=lambda _: None)
        link.close()
    check("wait_for_obs succeeds when OBS answers", ok)


def test_wait_for_obs_gives_up_at_deadline() -> None:
    link = jarvis.ObsLink("127.0.0.1", 1, PASSWORD, timeout=0.2)
    ok = jarvis.wait_for_obs(link, 0.0, sleep=lambda _: None)
    link.close()
    check("wait_for_obs times out when OBS is absent", ok is False)


def new_trigger(clock: Clock, decoys: list[str] | None = None) -> jarvis.TwoStageTrigger:
    return jarvis.TwoStageTrigger("gennaro", "clip", 3.0, 10, 0.5,
                                  decoys or [], clock=clock)


def rec(text: str, conf: float = 1.0) -> jarvis.Recognition:
    return jarvis.Recognition(text, conf)


def test_two_stage_wake_then_command() -> None:
    clock = Clock()
    trigger = new_trigger(clock)
    wake = trigger.feed(rec("gennaro"))
    clock.now += 1
    command = trigger.feed(rec("clip"))
    check("wake then command within 3 s fires",
          not wake.matched and command.matched and command.reason == "fire",
          f"{wake} {command}")


def test_two_stage_window_expires() -> None:
    clock = Clock()
    trigger = new_trigger(clock)
    trigger.feed(rec("gennaro"))
    clock.now += 4
    late = trigger.feed(rec("clip"))
    check("command after 3 s does not fire",
          not late.matched and late.reason == "near-miss", repr(late))


def test_single_final_with_both_words() -> None:
    trigger = new_trigger(Clock())
    decision = trigger.feed(rec("gennaro clip"))
    check("one final with wake and command fires",
          decision.matched and decision.reason == "fire", repr(decision))


def test_decoy_never_fires() -> None:
    trigger = new_trigger(Clock(), ["jarvis clip", "jarvis clip that"])
    decision = trigger.feed(rec("jarvis clip that"))
    check("decoy never fires",
          not decision.matched and decision.reason == "decoy", repr(decision))


def test_unknown_words_are_not_logged() -> None:
    trigger = new_trigger(Clock())
    decision = trigger.feed(rec("[unk]", 0.3))
    check("unrelated unknown speech is ignored, not a near-miss",
          decision.reason == "ignored", repr(decision))


def test_low_confidence_does_not_fire() -> None:
    trigger = new_trigger(Clock())
    decision = trigger.feed(rec("gennaro clip", 0.2))
    check("low confidence does not fire",
          not decision.matched and decision.reason == "near-miss", repr(decision))


def test_config_numbers_are_validated_without_echoing_values() -> None:
    try:
        jarvis.config_number({"min_confidence": "secret-token"}, "min_confidence",
                             0.7, 0.0, 1.0)
    except SystemExit as exc:
        ok = "min_confidence" in str(exc) and "secret-token" not in str(exc)
    else:
        ok = False
    check("bad numeric config is rejected without echoing value", ok)


def test_log_path_must_be_a_log_file() -> None:
    try:
        jarvis.validate_log_path("transcript.txt")
    except SystemExit:
        rejected = True
    else:
        rejected = False
    check("log path must end in .log", rejected and jarvis.validate_log_path("heard.log") == "heard.log")


def test_password_is_redacted() -> None:
    output = jarvis.redact("auth failed for supersecretpassword", "supersecretpassword")
    check("password removed from error text", "supersecretpassword" not in output and "***" in output, output)


def test_helper_starts_inactive_replay_buffer() -> None:
    with MockOBS(buffer_active=False) as mock:
        link = jarvis.ObsLink("127.0.0.1", mock.port, PASSWORD, timeout=1.0)
        result = link.ensure_active()
        active = link.active()
        link.close()
    ok = (result == "started" and active is True
          and "StartReplayBuffer" in mock.requests)
    check("inactive replay buffer is started", ok, f"{result} {mock.requests}")


def test_helper_leaves_active_replay_buffer_alone() -> None:
    with MockOBS(buffer_active=True) as mock:
        link = jarvis.ObsLink("127.0.0.1", mock.port, PASSWORD, timeout=1.0)
        result = link.ensure_active()
        link.close()
    ok = result == "active" and "StartReplayBuffer" not in mock.requests
    check("active replay buffer is left alone", ok, f"{result} {mock.requests}")


def new_wakes_trigger(clock: Clock) -> jarvis.TwoStageTrigger:
    return jarvis.TwoStageTrigger(["gennaro", "jarvis"], "clip", 3.0, 10, 0.5,
                                  ["service clip"], clock=clock)


def test_each_wake_fires() -> None:
    cases = [("gennaro clip", "gennaro clip"),
             ("jarvis clip", "jarvis clip"),
             ("jarvis clip that", "jarvis clip")]
    bad = []
    for heard, phrase in cases:
        d = new_wakes_trigger(Clock()).feed(rec(heard))
        if not (d.matched and d.reason == "fire" and d.phrase == phrase):
            bad.append((heard, repr(d)))
    check("all three phrases fire", not bad, str(bad))


def test_service_clip_stays_decoy() -> None:
    d = new_wakes_trigger(Clock()).feed(rec("service clip"))
    check("service clip stays a decoy",
          not d.matched and d.reason == "decoy", repr(d))


def test_cooldown_shared_across_wakes() -> None:
    trigger = new_wakes_trigger(Clock())
    first = trigger.feed(rec("gennaro clip"))
    second = trigger.feed(rec("jarvis clip"))
    check("cooldown is shared across phrases",
          first.matched and second.suppressed and second.reason == "cooldown",
          f"{first} {second}")


def test_window_shared_across_wakes() -> None:
    clock = Clock()
    trigger = new_wakes_trigger(clock)
    wake = trigger.feed(rec("jarvis"))
    clock.now += 1
    command = trigger.feed(rec("clip"))
    check("jarvis arms the shared 3 s window",
          not wake.matched and command.matched and command.reason == "fire"
          and command.phrase == "jarvis clip", f"{wake} {command}")


def test_window_expires_for_second_wake() -> None:
    clock = Clock()
    trigger = new_wakes_trigger(clock)
    trigger.feed(rec("jarvis"))
    clock.now += 4
    late = trigger.feed(rec("clip"))
    check("second wake window expires after 3 s",
          not late.matched and late.reason == "near-miss", repr(late))


def test_single_wake_still_works() -> None:
    trigger = jarvis.TwoStageTrigger("gennaro", "clip", 3.0, 10, 0.5,
                                     clock=Clock())
    d = trigger.feed(rec("gennaro clip"))
    check("single-string wake still fires", d.matched and d.reason == "fire", repr(d))


def test_cooldown() -> None:
    clock = Clock()
    trigger = new_trigger(clock)

    first = trigger.feed(rec("gennaro clip"))
    clock.now += 5
    second = trigger.feed(rec("gennaro clip"))
    clock.now += 6  # 11 s after the first
    third = trigger.feed(rec("gennaro clip"))
    other = trigger.feed(rec("buongiorno"))

    ok = (
        first.matched and not first.suppressed
        and second.matched and second.suppressed and 4.9 < second.remaining < 5.1
        and third.matched and not third.suppressed
        and not other.matched
    )
    check("cooldown", ok, f"{first} {second} {third} {other}")


def ensure_tts(text: str, voice: str, name: str) -> str:
    wav = os.path.join(os.environ.get("TEMP", "."), name)
    if not os.path.exists(wav):
        subprocess.run(
            ["powershell", "-ExecutionPolicy", "Bypass", "-File",
             os.path.join(HERE, "make_tts.ps1"), "-Text", text,
             "-Out", wav, "-Voice", voice],
            check=True, capture_output=True, text=True,
        )
    return wav


def gennaro_wav() -> str:
    return ensure_tts("gennaro clippa", "Microsoft Elsa Desktop", "tts-gennaro.wav")


def lookalike_wav() -> str:
    # The old English phrase, spoken by an Italian voice: the case that used to
    # be forced onto "gennaro clip" by the one-path grammar.
    return ensure_tts("jarvis clip that", "Microsoft Elsa Desktop", "tts-lookalike.wav")


def write_config(path: str, log_path: str, cooldown: float = 10,
                 trigger: list[str] | None = None,
                 decoys: list[str] | None = None) -> None:
    config = {
        "model_path": os.path.join(ROOT, "models", "vosk-model-small-it-0.22"),
        "language": "it",
        "phrase": "gennaro clippa",
        "wake_word": ["gennaro", "jarvis"],
        "command": "clip",
        "command_window_seconds": 3,
        "min_confidence": 0.7,  # shipped config.json value; wav tests use it too
        "trigger": (trigger if trigger is not None
                    else ["gennaro clip", "jarvis clip", "jarvis clip that"]),
        "decoys": decoys if decoys is not None else ["service clip"],
        "cooldown_seconds": cooldown,
        "device": None,
        "log_path": log_path,
    }
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(config, fh)


def run_wav(wav: str, repeats: int = 1, buffer_active: bool = True,
            extra_args: list[str] | None = None) -> tuple[int, MockOBS, str]:
    workdir = tempfile.mkdtemp(prefix="jarvis-test-")
    config_path = os.path.join(workdir, "config.json")
    log_path = os.path.join(workdir, "heard.log")
    write_config(config_path, log_path)
    with MockOBS(buffer_active=buffer_active) as mock:
        rc = jarvis.main([
            "--config", config_path, "--wav", wav, "--wav-repeat", str(repeats),
            "--port", str(mock.port), "--password", PASSWORD, "--no-partials",
            *(extra_args or []),
        ])
    log = open(log_path, encoding="utf-8").read() if os.path.exists(log_path) else ""
    return rc, mock, log


def test_end_to_end() -> None:
    rc, mock, log = run_wav(gennaro_wav(), repeats=3)
    saves = mock.requests.count("SaveReplayBuffer")
    ok = rc == 0 and saves == 1 and "saved" in log and "cooldown" in log
    check("wav run saves once, then cools down", ok,
          f"rc={rc} saves={saves} requests={mock.requests} log={log!r}")


def test_jarvis_lookalike_wav_fires() -> None:
    rc, mock, log = run_wav(lookalike_wav(), repeats=2)
    saves = mock.requests.count("SaveReplayBuffer")
    ok = rc == 0 and saves == 1 and "saved" in log
    check("jarvis clip that wav saves once", ok,
          f"rc={rc} saves={saves} log={log!r}")


def test_log_includes_confidence() -> None:
    path = os.path.join(tempfile.mkdtemp(prefix="jarvis-log-"), "heard.log")
    log = jarvis.HeardLog(path)
    log.write("gennaro", "near-miss wake", 0.82)
    with open(path, encoding="utf-8") as fh:
        content = fh.read()
    check("persistent log records confidence", "conf=0.82" in content, repr(content))


def test_debug_log_has_no_full_transcript() -> None:
    wav = ensure_tts("ciao come stai oggi", "Microsoft Elsa Desktop", "tts-unrelated.wav")
    rc, _, log = run_wav(wav, extra_args=["--debug"])
    lowered = log.lower()
    ok = rc == 0 and "ciao" not in lowered and "stai" not in lowered and "oggi" not in lowered
    check("debug mode does not log unrelated speech", ok, f"rc={rc} log={log!r}")


def test_buffer_inactive() -> None:
    rc, mock, _ = run_wav(gennaro_wav(), buffer_active=False)
    ok = rc == 0 and "SaveReplayBuffer" not in mock.requests
    check("does not save while the buffer is stopped", ok, f"rc={rc} requests={mock.requests}")


def test_committed_config_enables_both_wakes() -> None:
    config = jarvis.load_config(os.path.join(ROOT, "config.json"))
    wakes = jarvis.string_list(config["wake_word"], "wake_word")
    grammar = jarvis.build_grammar(config, wakes)
    wanted = ("gennaro", "jarvis", "gennaro clip", "jarvis clip",
              "jarvis clip that", "service clip")
    check("committed config has both wake words",
          wakes == ["gennaro", "jarvis"], str(wakes))
    check("service clip is the only decoy",
          config["decoys"] == ["service clip"], str(config["decoys"]))
    check("grammar accepts all spoken phrases",
          all(p in grammar for p in wanted), str(grammar))


def run_main_result(argv: list[str]) -> tuple[int, str]:
    buffer = StringIO()
    with redirect_stdout(buffer):
        rc = jarvis.main(argv)
    return rc, buffer.getvalue()


def run_main_capture(argv: list[str]) -> str:
    return run_main_result(argv)[1]


def test_stop_buffer_stops_active_buffer_and_polls_until_inactive() -> None:
    with MockOBS(buffer_active=True) as mock:
        rc, out = run_main_result([
            "--stop-buffer", "--port", str(mock.port), "--password", PASSWORD,
        ])
    ok = (rc == 0 and out == "" and "StopReplayBuffer" in mock.requests
          and mock.requests[-1] == "GetReplayBufferStatus"
          and "StartReplayBuffer" not in mock.requests
          and "SaveReplayBuffer" not in mock.requests)
    check("stop buffer stops the active buffer and polls until inactive", ok,
          f"rc={rc} out={out!r} requests={mock.requests}")


def test_stop_buffer_skips_when_recording_or_streaming() -> None:
    bad = []
    for kwargs in ({"record_active": True}, {"stream_active": True}):
        with MockOBS(buffer_active=True, **kwargs) as mock:
            rc, out = run_main_result([
                "--stop-buffer", "--port", str(mock.port), "--password", PASSWORD,
            ])
        if rc != 0 or out != "" or "StopReplayBuffer" in mock.requests:
            bad.append((kwargs, rc, out, mock.requests))
    check("stop buffer skips recording or streaming OBS", not bad, str(bad))


def test_stop_buffer_skips_when_status_requests_unsupported() -> None:
    with MockOBS(buffer_active=True, refuse_status=True) as mock:
        rc, out = run_main_result([
            "--stop-buffer", "--port", str(mock.port), "--password", PASSWORD,
        ])
    ok = rc == 0 and out == "" and "StopReplayBuffer" not in mock.requests
    check("stop buffer skips when status is unsupported", ok,
          f"rc={rc} out={out!r} requests={mock.requests}")


def test_stop_buffer_times_out_without_hanging() -> None:
    with MockOBS(buffer_active=True, keep_buffer_active=True) as mock:
        link = jarvis.ObsLink("127.0.0.1", mock.port, PASSWORD, timeout=1.0)
        result = link.stop_buffer(poll_timeout=0.6, poll_interval=0.1)
        link.close()
    stop_index = mock.requests.index("StopReplayBuffer") if "StopReplayBuffer" in mock.requests else -1
    polls = mock.requests[stop_index + 1:].count("GetReplayBufferStatus") if stop_index >= 0 else 0
    check("stop buffer times out without hanging", result == "failed" and polls >= 2,
          f"result={result} polls={polls} requests={mock.requests}")


def test_stop_buffer_respects_an_overall_time_budget() -> None:
    with MockOBS(buffer_active=True, keep_buffer_active=True, stop_delay=4.0) as mock:
        link = jarvis.ObsLink("127.0.0.1", mock.port, PASSWORD, timeout=1.0)
        started = time.monotonic()
        result = link.stop_buffer(poll_timeout=0.6, poll_interval=0.1)
        elapsed = time.monotonic() - started
        link.close()
    ok = result == "failed" and elapsed < 3.2 and "StopReplayBuffer" in mock.requests
    check("stop buffer respects an overall time budget", ok,
          f"result={result} elapsed={elapsed:.2f}s requests={mock.requests}")


def test_stop_buffer_cli_redacts_errors() -> None:
    rc, out = run_main_result([
        "--stop-buffer", "--port", "1", "--password", PASSWORD,
    ])
    check("stop buffer redacts connection errors",
          rc == 1 and out.strip() == "buffer stop unavailable" and PASSWORD not in out,
          f"rc={rc} out={out!r}")


def test_cli_modes_redact_malformed_port_env() -> None:
    workdir = tempfile.mkdtemp(prefix="jarvis-port-env-")
    for name in ("jarvis.py", "obs_ws.py"):
        with open(os.path.join(ROOT, name), encoding="utf-8") as src:
            with open(os.path.join(workdir, name), "w", encoding="utf-8") as dst:
                dst.write(src.read())
    env = dict(os.environ, OBS_WS_PORT="notanumber")
    script = os.path.join(workdir, "jarvis.py")
    stop = subprocess.run(
        [sys.executable, script, "--stop-buffer"],
        capture_output=True, text=True, env=env, timeout=30, check=False,
    )
    status = subprocess.run(
        [sys.executable, script, "--status-json"],
        capture_output=True, text=True, env=env, timeout=30, check=False,
    )
    stop_clean = (stop.returncode == 1 and stop.stdout.strip() == "buffer stop unavailable"
                  and "Traceback" not in stop.stderr
                  and workdir not in stop.stdout + stop.stderr)
    status_clean = (status.returncode == 0 and status.stdout.strip().startswith("{")
                    and "Traceback" not in status.stderr
                    and workdir not in status.stdout + status.stderr)
    check("stop buffer redacts a malformed port in the environment", stop_clean,
          f"rc={stop.returncode} out={stop.stdout!r} err={stop.stderr!r}")
    check("status json redacts a malformed port in the environment", status_clean,
          f"rc={status.returncode} out={status.stdout!r} err={status.stderr!r}")


def test_status_json_reports_buffer_and_never_echoes_password() -> None:
    with MockOBS(buffer_active=True) as mock:
        out = run_main_capture([
            "--status-json", "--port", str(mock.port), "--password", PASSWORD,
            "--no-partials",
        ])
    check("status json emits exactly the two expected fields",
          out.strip() == '{"reachable":true,"replay_buffer_active":true}', out)
    check("status json hides password", PASSWORD not in out and mock.port > 0, out)
    check("status json makes only a read-only request",
          mock.requests == ["GetReplayBufferStatus"], str(mock.requests))


def test_status_json_is_read_only_and_handles_unreachable() -> None:
    out = run_main_capture(["--status-json", "--port", "1", "--no-partials"])
    data = json.loads(out)
    check("status json reports unreachable without starting a buffer",
          data.get("reachable") is False and data.get("replay_buffer_active") is None, out)
    check("status json does not start replay buffer", "StartReplayBuffer" not in out, out)


def test_status_json_cli_does_not_leak_paths_when_speech_import_fails() -> None:
    workdir = tempfile.mkdtemp(prefix="jarvis-status-import-")
    for name in ("jarvis.py", "obs_ws.py"):
        with open(os.path.join(ROOT, name), encoding="utf-8") as src:
            with open(os.path.join(workdir, name), "w", encoding="utf-8") as dst:
                dst.write(src.read())
    proc = subprocess.run(
        [sys.executable, os.path.join(workdir, "jarvis.py"), "--status-json", "--port", "1"],
        capture_output=True, text=True, timeout=30, check=False,
    )
    leaked = workdir in proc.stderr or workdir in proc.stdout or "Traceback" in proc.stderr
    check("status json cli hides paths when speech is missing",
          not leaked and proc.returncode == 0 and proc.stdout.strip().startswith("{"),
          f"rc={proc.returncode} out={proc.stdout!r} err={proc.stderr!r}")


def test_status_json_with_list_devices_does_not_leak_paths() -> None:
    workdir = tempfile.mkdtemp(prefix="jarvis-status-flags-")
    for name in ("jarvis.py", "obs_ws.py"):
        with open(os.path.join(ROOT, name), encoding="utf-8") as src:
            with open(os.path.join(workdir, name), "w", encoding="utf-8") as dst:
                dst.write(src.read())
    proc = subprocess.run(
        [sys.executable, os.path.join(workdir, "jarvis.py"),
         "--status-json", "--list-devices", "--port", "1"],
        capture_output=True, text=True, timeout=30, check=False,
    )
    leaked = workdir in proc.stderr or workdir in proc.stdout or "Traceback" in proc.stderr
    check("status json with list-devices hides paths",
          not leaked and proc.returncode == 0 and proc.stdout.strip().startswith("{"),
          f"rc={proc.returncode} out={proc.stdout!r} err={proc.stderr!r}")


def test_list_devices_still_uses_lazy_speech_import() -> None:
    fake = types.ModuleType("speech")
    called: list[bool] = []
    fake.list_devices = lambda: called.append(True)  # type: ignore[attr-defined]
    old_module = sys.modules.get("speech")
    old_speech = jarvis.speech
    sys.modules["speech"] = fake
    try:
        rc = jarvis.main(["--list-devices"])
    finally:
        if old_module is None:
            sys.modules.pop("speech", None)
        else:
            sys.modules["speech"] = old_module
        jarvis.speech = old_speech
    check("list devices still works with lazy import", rc == 0 and called, f"rc={rc} called={called}")


def main() -> int:
    test_matching()
    test_local_config_overlay()
    test_wait_for_obs_returns_when_server_is_up()
    test_wait_for_obs_gives_up_at_deadline()
    test_config_numbers_are_validated_without_echoing_values()
    test_log_path_must_be_a_log_file()
    test_password_is_redacted()
    test_helper_starts_inactive_replay_buffer()
    test_helper_leaves_active_replay_buffer_alone()
    test_each_wake_fires()
    test_service_clip_stays_decoy()
    test_cooldown_shared_across_wakes()
    test_window_shared_across_wakes()
    test_window_expires_for_second_wake()
    test_single_wake_still_works()
    test_two_stage_wake_then_command()
    test_two_stage_window_expires()
    test_single_final_with_both_words()
    test_decoy_never_fires()
    test_unknown_words_are_not_logged()
    test_low_confidence_does_not_fire()
    test_cooldown()
    model_test(test_end_to_end)
    model_test(test_jarvis_lookalike_wav_fires)
    test_log_includes_confidence()
    model_test(test_debug_log_has_no_full_transcript)
    model_test(test_buffer_inactive)
    test_committed_config_enables_both_wakes()
    test_status_json_reports_buffer_and_never_echoes_password()
    test_status_json_is_read_only_and_handles_unreachable()
    test_status_json_cli_does_not_leak_paths_when_speech_import_fails()
    test_status_json_with_list_devices_does_not_leak_paths()
    test_list_devices_still_uses_lazy_speech_import()
    test_stop_buffer_stops_active_buffer_and_polls_until_inactive()
    test_stop_buffer_skips_when_recording_or_streaming()
    test_stop_buffer_skips_when_status_requests_unsupported()
    test_stop_buffer_times_out_without_hanging()
    test_stop_buffer_respects_an_overall_time_budget()
    test_stop_buffer_cli_redacts_errors()
    test_cli_modes_redact_malformed_port_env()
    failed = [name for ok, name in results if not ok]
    tail = f", {len(skipped)} skipped" if skipped else ""
    print(f"\n{len(results) - len(failed)}/{len(results)} passed{tail}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
