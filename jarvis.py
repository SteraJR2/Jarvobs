"""Step 3: say the phrase, save the replay buffer.

Listens only while OBS's replay buffer is running, recognizes with a
grammar-restricted Vosk model (so out-of-phrase speech becomes [unk]), fires at
most once per cooldown, beeps, and logs only matches, near-misses and decoys —
never a full transcript of unrelated speech.

    python jarvis.py
    python jarvis.py --list-devices
    python jarvis.py --wav tests/tts.wav --wav-repeat 3   # test without a mic
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import threading
import time
import wave
from datetime import datetime
from typing import Iterator, NamedTuple

# Loaded lazily in main() so a status-only CLI call never prints an import
# traceback containing local paths.
speech = None  # type: ignore[assignment]
from obs_ws import OBSClient, OBSWebSocketError, obs_websocket_config

ROOT = os.path.dirname(os.path.abspath(__file__))
POLL_SECONDS = 2.0
_PUNCT = re.compile(r"[^\w\s']+", re.UNICODE)


# -- matching ----------------------------------------------------------------
def normalize(text: str) -> list[str]:
    return _PUNCT.sub(" ", text.lower()).split()


def find_phrase(text: str, phrases: list[str]) -> str | None:
    """Return the configured phrase heard inside `text`, as a contiguous run of words.

    When several match (e.g. "jarvis clip" and "jarvis clip that"), the longest wins
    so logs name what was actually heard.
    """
    heard = normalize(text)
    best: str | None = None
    best_len = 0
    for phrase in phrases:
        want = normalize(phrase)
        if not want or len(want) <= best_len:
            continue
        for start in range(len(heard) - len(want) + 1):
            if heard[start:start + len(want)] == want:
                best, best_len = phrase, len(want)
                break
    return best


class Decision(NamedTuple):
    matched: bool
    phrase: str | None = None
    suppressed: bool = False
    remaining: float = 0.0
    reason: str = "ignored"


class Recognition(NamedTuple):
    """One finalized Vosk result: its words and the weakest word confidence."""
    text: str
    min_confidence: float = 1.0


class TwoStageTrigger:
    """Wake word arms a short window; a command inside it saves one clip."""

    def __init__(self, wake: str | list[str], command: str, command_window_seconds: float,
                 cooldown_seconds: float, min_confidence: float,
                 decoys: list[str] | None = None, clock=time.monotonic):
        self.wakes = [normalize(w) for w in string_list(wake, "wake_word")]
        self.wakes = [w for w in self.wakes if w]
        self.command = normalize(command)
        self.window = float(command_window_seconds)
        self.cooldown = float(cooldown_seconds)
        self.min_confidence = float(min_confidence)
        self.decoys = decoys or []
        self._clock = clock
        self._armed_at: float | None = None
        self._armed_wake: list[str] | None = None
        self._last: float | None = None

    @staticmethod
    def contains(words: list[str], phrase: list[str]) -> bool:
        return bool(phrase) and any(
            words[i:i + len(phrase)] == phrase for i in range(len(words) - len(phrase) + 1)
        )

    @staticmethod
    def find_index(words: list[str], phrase: list[str]) -> int | None:
        if not phrase:
            return None
        for i in range(len(words) - len(phrase) + 1):
            if words[i:i + len(phrase)] == phrase:
                return i
        return None

    def match_wake(self, words: list[str]) -> tuple[list[str], int] | None:
        for wake in self.wakes:
            index = self.find_index(words, wake)
            if index is not None:
                return wake, index
        return None

    def feed(self, recognition: Recognition, now: float | None = None) -> Decision:
        now = self._clock() if now is None else now
        words = normalize(recognition.text)
        decoy = find_phrase(recognition.text, self.decoys)
        if decoy:
            self._armed_at = None
            self._armed_wake = None
            return Decision(False, phrase=decoy, reason="decoy")
        if not words or words == normalize("[unk]"):
            self._armed_at = None
            self._armed_wake = None
            return Decision(False, reason="ignored")
        if recognition.min_confidence < self.min_confidence:
            self._armed_at = None
            self._armed_wake = None
            return Decision(False, reason="near-miss")

        wake_match = self.match_wake(words)
        command_index = self.find_index(words, self.command)
        in_window = self._armed_at is not None and now - self._armed_at <= self.window
        paired = (wake_match is not None and command_index is not None
                  and wake_match[1] < command_index)

        if not (paired or (command_index is not None and in_window)):
            if wake_match:
                self._armed_at = now
                self._armed_wake = wake_match[0]
                return Decision(False, reason="wake")
            self._armed_at = None
            self._armed_wake = None
            return Decision(False, reason="near-miss" if command_index is not None else "ignored")

        fired_wake = wake_match[0] if paired else self._armed_wake
        self._armed_at = None
        self._armed_wake = None
        phrase = f"{' '.join(fired_wake or self.wakes[0])} {' '.join(self.command)}"
        if self._last is not None and now - self._last < self.cooldown:
            return Decision(True, phrase, suppressed=True,
                            remaining=self.cooldown - (now - self._last), reason="cooldown")
        self._last = now
        return Decision(True, phrase, reason="fire")


# -- OBS ---------------------------------------------------------------------
class ObsLink:
    """Lazy, self-healing connection: OBS may start after us, or restart."""

    def __init__(self, host: str, port: int, password: str | None, timeout: float = 2.0):
        self.host = host
        self.port = port
        self.password = password
        self.timeout = timeout
        self.client: OBSClient | None = None
        self.last_error: str | None = None

    def _connect(self) -> bool:
        if self.client is not None:
            return True
        try:
            self.client = OBSClient(self.host, self.port, self.password, self.timeout).connect()
            self.last_error = None
            return True
        except OBSWebSocketError as exc:
            self.client = None
            self.last_error = str(exc)
            return False

    def _drop(self, exc: Exception) -> None:
        self.last_error = str(exc)
        if self.client is not None:
            self.client.close()
            self.client = None

    def active(self) -> bool | None:
        if not self._connect():
            return None
        try:
            return bool(self.client.request("GetReplayBufferStatus", timeout=1.5).get("outputActive"))
        except OBSWebSocketError as exc:
            self._drop(exc)
            return None

    def status(self) -> dict[str, bool | None]:
        """Read-only probe for the launcher UI; never starts the replay buffer."""
        if not self._connect():
            return {"reachable": False, "replay_buffer_active": None}
        try:
            state = self.client.request("GetReplayBufferStatus", timeout=1.5)
        except OBSWebSocketError as exc:
            self._drop(exc)
            return {"reachable": False, "replay_buffer_active": None}
        return {"reachable": True, "replay_buffer_active": bool(state.get("outputActive"))}

    def ensure_active(self) -> str:
        """Start the replay buffer if OBS left it stopped.

        Returns 'active', 'started', 'unavailable' or 'failed'.
        """
        if not self._connect():
            return "unavailable"
        try:
            status = self.client.request("GetReplayBufferStatus", timeout=1.5)
            if bool(status.get("outputActive")):
                return "active"
            self.client.request("StartReplayBuffer", timeout=15.0)
            return "started"
        except OBSWebSocketError as exc:
            self._drop(exc)
            return "failed"

    def stop_buffer(self, poll_timeout: float = 5.0, poll_interval: float = 0.25) -> str:
        """Stop only the replay buffer, never a recording or a stream.

        Returns 'stopped', 'inactive', 'busy', 'unavailable' or 'failed'.
        'busy' means recording/streaming is active or its status is unknown:
        leave OBS's own prompt alone instead of guessing.
        """
        if not self._connect():
            return "unavailable"
        # One budget covers every request. Connection time is already capped by
        # ObsLink's timeout; the extra two seconds leave room for the stop call.
        deadline = time.monotonic() + max(1.0, poll_timeout + 2.0)

        def request(request_type: str, timeout: float) -> dict:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise OBSWebSocketError("stop buffer deadline exceeded")
            return self.client.request(request_type, timeout=min(timeout, remaining))

        try:
            for request_type in ("GetRecordStatus", "GetStreamStatus"):
                try:
                    state = request(request_type, 1.5)
                except (OBSWebSocketError, TimeoutError):
                    return "busy"
                if bool(state.get("outputActive")):
                    return "busy"
            state = request("GetReplayBufferStatus", 1.5)
            if not bool(state.get("outputActive")):
                return "inactive"
            request("StopReplayBuffer", 5.0)
            poll_deadline = min(deadline, time.monotonic() + max(0.0, poll_timeout))
            while True:
                poll_remaining = poll_deadline - time.monotonic()
                if poll_remaining <= 0:
                    return "failed"
                state = request("GetReplayBufferStatus", min(1.5, poll_remaining))
                if not bool(state.get("outputActive")):
                    return "stopped"
                time.sleep(min(poll_interval, max(0.0, poll_deadline - time.monotonic())))
        except (OBSWebSocketError, TimeoutError) as exc:
            self._drop(exc)
            return "failed"

    def save(self) -> None:
        if not self._connect():
            raise OBSWebSocketError(self.last_error or "not connected to OBS")
        try:
            self.client.request("SaveReplayBuffer", timeout=15.0)
        except OBSWebSocketError as exc:
            self._drop(exc)
            raise

    def close(self) -> None:
        if self.client is not None:
            self.client.close()
            self.client = None


def wait_for_obs(link: ObsLink, seconds: float, sleep=time.sleep) -> bool:
    """Poll obs-websocket until it answers or `seconds` elapse."""
    deadline = time.monotonic() + max(0.0, seconds)
    while True:
        if link.active() is not None:
            return True
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return False
        sleep(min(0.5, remaining))


def beep(saved: bool) -> None:
    def play() -> None:
        try:
            import winsound
            if saved:
                winsound.Beep(880, 110)
                winsound.Beep(1320, 130)
            else:
                winsound.Beep(280, 260)
        except Exception:
            pass

    threading.Thread(target=play, daemon=True).start()


# -- audio sources -----------------------------------------------------------
def mic_chunks(stream, rate: int) -> Iterator[tuple[bytes, bool]]:
    while True:
        yield speech.read_chunk(stream, rate)


def wav_chunks(path: str, repeats: int = 1) -> Iterator[tuple[bytes, bool]]:
    with wave.open(path, "rb") as wav:
        if wav.getframerate() != speech.SAMPLE_RATE or wav.getnchannels() != 1:
            raise SystemExit(
                f"{path} must be 16 kHz mono, got {wav.getframerate()} Hz / "
                f"{wav.getnchannels()} channels"
            )
        silence = b"\x00\x00" * (speech.SAMPLE_RATE // 2)  # 0.5 s, flushes the decoder
        for _ in range(max(1, repeats)):
            wav.rewind()
            while True:
                chunk = wav.readframes(speech.BLOCK_FRAMES)
                if not chunk:
                    break
                yield chunk, False
            yield silence, False


def config_number(config: dict, key: str, default: float, low: float, high: float) -> float:
    """Read a bounded numeric setting without echoing its raw value in errors."""
    try:
        value = float(config.get(key, default))
    except (TypeError, ValueError):
        raise SystemExit(f"config: {key} must be a number in {low:g}-{high:g}") from None
    if not low <= value <= high:
        raise SystemExit(f"config: {key} must be a number in {low:g}-{high:g}")
    return value


def string_list(value: str | list[str] | tuple[str, ...], key: str = "value") -> list[str]:
    """Normalize a config string or list to stripped, non-empty strings."""
    if isinstance(value, str):
        items = [value]
    elif isinstance(value, (list, tuple)):
        items = list(value)
    else:
        raise SystemExit(f"config: {key} must be a string or list of strings")
    result = [str(item).strip() for item in items if str(item).strip()]
    if not result:
        raise SystemExit(f"config: {key} must not be empty")
    return result


def build_grammar(config: dict, wakes: list[str]) -> list[str]:
    """Build the Vosk grammar from every wake and its command combinations."""
    command = config.get("command") or "clip"
    phrases = [*wakes, command, *[f"{w} {command}" for w in wakes],
               *(config.get("trigger") or []), *(config.get("decoys") or [])]
    return list(dict.fromkeys(phrases))


def validate_log_path(path: str) -> str:
    """Only .log files match .gitignore, so debug output cannot be staged."""
    if not str(path).lower().endswith(".log"):
        raise SystemExit("config: log_path must end in .log so git ignores it")
    return path


def redact(text: str, secret: str | None) -> str:
    """Keep a websocket password out of console lines and persisted logs."""
    return text.replace(secret, "***") if secret else text


# -- logging -----------------------------------------------------------------
class HeardLog:
    def __init__(self, path: str):
        self.path = path
        os.makedirs(os.path.dirname(os.path.abspath(path)) or ".", exist_ok=True)

    def write(self, heard: str, result: str, confidence: float | None = None) -> None:
        conf = "" if confidence is None else f"\tconf={confidence:.2f}"
        line = f"{datetime.now():%Y-%m-%d %H:%M:%S}\theard={heard!r}\tresult={result}{conf}\n"
        try:
            with open(self.path, "a", encoding="utf-8") as fh:
                fh.write(line)
        except OSError as exc:
            print(f"(could not write {self.path}: {exc})")


# -- main loop ---------------------------------------------------------------
def load_config(path: str) -> dict:
    """Committed defaults plus the untracked config.local.json beside them."""
    config: dict = {}
    try:
        with open(path, encoding="utf-8") as fh:
            config.update(json.load(fh))
    except OSError:
        pass
    local_path = os.path.join(os.path.dirname(os.path.abspath(path)), "config.local.json")
    try:
        with open(local_path, encoding="utf-8") as fh:
            config.update(json.load(fh))
    except FileNotFoundError:
        pass
    except (OSError, ValueError) as exc:
        print(f"(warning: could not read {os.path.basename(local_path)}: {exc})")
    return config


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Save the OBS replay buffer when you say the phrase.")
    parser.add_argument("--config", default=os.path.join(ROOT, "config.json"))
    parser.add_argument("--model", help="Vosk model directory")
    parser.add_argument("--device", help="input device index or part of its name")
    parser.add_argument("--list-devices", action="store_true")
    parser.add_argument("--status-json", action="store_true",
                        help="print read-only OBS state as one compact JSON line")
    parser.add_argument("--stop-buffer", action="store_true",
                        help="stop only the replay buffer (used when Quit closes OBS)")
    parser.add_argument("--no-partials", action="store_true")
    parser.add_argument("--debug", action="store_true",
                        help="print every finalized recognition with confidences (console only)")
    parser.add_argument("--host", default=None)
    parser.add_argument("--port", type=int, default=None)
    parser.add_argument("--password", default=None)
    parser.add_argument("--cooldown", type=float, default=None)
    parser.add_argument("--wait-obs", type=float, default=60.0,
                        help="seconds to wait for obs-websocket at startup (default: 60)")
    parser.add_argument("--wav", help="feed a 16 kHz mono wav instead of the mic (testing)")
    parser.add_argument("--wav-repeat", type=int, default=1, help="play --wav N times (testing)")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    global speech
    args = parse_args(argv)
    obs_cfg = obs_websocket_config()
    try:
        host = args.host or os.environ.get("OBS_WS_HOST", "127.0.0.1")
        port = args.port or int(os.environ.get("OBS_WS_PORT", obs_cfg.get("server_port", 4455)))
        password = args.password or os.environ.get("OBS_WS_PASSWORD", obs_cfg.get("server_password"))
    except Exception:
        if not (args.status_json or args.stop_buffer):
            raise
        # Launcher modes emit only fixed, redacted outcomes. An unreachable
        # endpoint gives the same answer as an OBS that is not running.
        host, port, password = "127.0.0.1", 1, None

    if args.status_json:
        link = ObsLink(host, port, password, timeout=2.0)
        try:
            data = link.status()
        except Exception:
            # Never let a raw exception (which may contain a path or password)
            # reach the launcher. Report only the two boolean facts.
            data = {"reachable": False, "replay_buffer_active": None}
        finally:
            link.close()
        print(json.dumps(data, separators=(",", ":")))
        return 0

    if args.stop_buffer:
        link = ObsLink(host, port, password, timeout=2.0)
        try:
            ok = link.stop_buffer() in ("stopped", "inactive", "busy")
        except Exception:
            # Never let a raw exception (which may contain a path or password)
            # reach the launcher. Only a fixed redacted line is printed.
            ok = False
        finally:
            link.close()
        if not ok:
            print("buffer stop unavailable")
            return 1
        return 0

    import speech  # only load the audio stack after the status and stop branches
    if args.list_devices:
        speech.list_devices()
        return 0

    config = load_config(args.config)

    model_path = args.model or config.get("model_path") or "models/vosk-model-small-it-0.22"
    if not os.path.isabs(model_path):
        model_path = os.path.join(ROOT, model_path)

    wakes = string_list(config.get("wake_word") or "gennaro", "wake_word")
    command = config.get("command") or "clip"
    window = config_number(config, "command_window_seconds", 3, 0.1, 60)
    threshold = config_number(config, "min_confidence", 0.5, 0.0, 1.0)
    trigger_phrases = config.get("trigger") or [f"{w} {command}" for w in wakes]
    decoys = config.get("decoys") or []
    # Decoys are decoded but never fire: they give the grammar an honest path for
    # lookalike phrases instead of forcing every input onto the trigger words.
    grammar = config.get("grammar") or build_grammar(config, wakes)
    cooldown = (args.cooldown if args.cooldown is not None
                else config_number(config, "cooldown_seconds", 10, 0, 3600))
    log_path = validate_log_path(config.get("log_path") or os.path.join(ROOT, "heard.log"))
    if not os.path.isabs(log_path):
        log_path = os.path.join(ROOT, log_path)

    link = ObsLink(host, port, password)
    trigger = TwoStageTrigger(wakes, command, window, cooldown, threshold, decoys)
    heard_log = HeardLog(log_path)

    print(f"OBS       : {host}:{port}")
    print(f"Model     : {os.path.basename(model_path)}")
    print(f"Trigger   : wakes {wakes!r} + {command!r} within {window:g}s")
    print(f"Confidence: min {threshold:g}")
    if decoys:
        print(f"Decoys    : {', '.join(decoys)}  (decoded, never fired)")
    print(f"Cooldown  : {cooldown:g} s")
    print(f"Log       : {log_path}")

    if not args.wav:
        print(f"Waiting for OBS (up to {args.wait_obs:g}s)...", flush=True)
        if wait_for_obs(link, args.wait_obs):
            print("OBS reachable.")
        else:
            print("OBS still unreachable; will keep retrying while listening.")
        buffer_state = link.ensure_active()
        if buffer_state == "started":
            print("Replay buffer was stopped; started it automatically.")
            heard_log.write("-", "replay buffer auto-started")
        elif buffer_state in ("unavailable", "failed"):
            print(f"Could not check replay buffer yet: {redact(str(link.last_error), password)}")

    try:
        print("Loading model...", end="", flush=True)
        model = speech.load_model(model_path)
        recognizer = speech.make_recognizer(model, grammar)
        recognizer.SetWords(True)  # word confidences drive the threshold
        print(" ready.")
    except speech.SpeechError as exc:
        print(f"\nError: {exc}")
        return 1

    stream = None
    if args.wav:
        chunks = wav_chunks(args.wav, args.wav_repeat)
        print(f"Audio     : {args.wav} (x{args.wav_repeat})")
    else:
        try:
            device = speech.resolve_device(args.device if args.device is not None else config.get("device"))
            stream, rate = speech.open_mic(device)
        except speech.SpeechError as exc:
            print(f"Error: {exc}")
            return 1
        chunks = mic_chunks(stream, rate)
        print(f"Microphone: {speech.describe_device(device)}")

    print("\nListening while the replay buffer runs. Ctrl+C to stop.\n")

    status_len = 0
    active: bool | None = None
    last_poll = 0.0
    was_active = False
    waiting_note = False

    def clear_status() -> None:
        nonlocal status_len
        if status_len:
            print("\r" + " " * status_len + "\r", end="", flush=True)
            status_len = 0

    def show_status(level: int, partial: str) -> None:
        nonlocal status_len
        if active is False:
            text = f"mic [{speech.level_bar(level)}] waiting for replay buffer"
        else:
            text = f"mic [{speech.level_bar(level)}] {speech.dbfs(level):5.1f} dB  {partial}"
        text = text[:120]
        print("\r" + text.ljust(status_len), end="", flush=True)
        status_len = max(status_len, len(text))

    try:
        for pcm, overflowed in chunks:
            now = time.monotonic()
            if now - last_poll >= POLL_SECONDS:
                last_poll = now
                active = link.active()
                if active and not was_active:
                    recognizer.Reset()
                    clear_status()
                    print("Replay buffer running - listening.")
                elif active is False and was_active:
                    clear_status()
                    print("Replay buffer stopped - waiting.")
                if active is None and not waiting_note:
                    clear_status()
                    print(f"OBS not reachable yet: {redact(str(link.last_error), password)}")
                    waiting_note = True
                was_active = bool(active)

            level = speech.rms(pcm)
            if overflowed:
                print("\n(audio overflow: the recognizer fell behind)")

            if active is False:
                show_status(level, "")
                continue

            if recognizer.AcceptWaveform(pcm):
                data = json.loads(recognizer.Result())
                text = data.get("text", "").strip()
                result_words = data.get("result", [])
                confidence = min(
                    (float(word.get("conf", 1.0)) for word in result_words), default=1.0
                )
                decision = trigger.feed(Recognition(text, confidence))
                clear_status()
                if args.debug:
                    wdesc = ", ".join(
                        f"{word.get('word')}:{word.get('conf', 0):.2f}" for word in result_words
                    )
                    print(f"[debug] heard={text!r} min_conf={confidence:.2f} "
                          f"[{wdesc}] -> {decision.reason}")
                if decision.reason == "ignored":
                    continue

                stamp = f"[{datetime.now():%H:%M:%S}]"
                if decision.reason == "wake":
                    print(f"{stamp} \"{text}\"  (wake - say {command!r})")
                    heard_log.write(text, "near-miss wake", confidence)
                    continue
                if not decision.matched:
                    note = (f"  (decoy: {decision.phrase})" if decision.reason == "decoy"
                            else "  (near-miss)")
                    print(f"{stamp} \"{text}\"{note}")
                    reason = (f"decoy {decision.phrase}" if decision.reason == "decoy"
                              else "near-miss low confidence or incomplete")
                    heard_log.write(text, reason, confidence)
                    continue
                if decision.suppressed:
                    print(f"{stamp} \"{text}\"  (cooldown, {decision.remaining:.0f}s left)")
                    heard_log.write(text, f"cooldown {decision.remaining:.0f}s left", confidence)
                else:
                    started = time.monotonic()
                    try:
                        link.save()
                    except OBSWebSocketError as exc:
                        failure = redact(str(exc), password)
                        print(f"{stamp} \"{text}\"  -> save FAILED: {failure}")
                        heard_log.write(text, f"save failed: {failure}", confidence)
                        beep(False)
                    else:
                        took = time.monotonic() - started
                        print(f"{stamp} \"{text}\"  -> clip saved ({took:.1f}s)")
                        heard_log.write(text, "saved", confidence)
                        beep(True)
            elif not args.no_partials:
                show_status(level, speech.partial_text(recognizer.PartialResult()))
    except KeyboardInterrupt:
        clear_status()
        print("Stopped.")
    finally:
        if stream is not None:
            stream.close()
        link.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
