"""Step 1: save the OBS replay buffer from the command line.

    python save_clip.py

Connects to obs-websocket (default 127.0.0.1:4455), asks OBS to save the replay
buffer, and prints what happened. The password is read from OBS's own config
unless --password / OBS_WS_PASSWORD is given.

Exit codes: 0 saved, 1 could not talk to OBS, 2 OBS refused (e.g. buffer not running).
"""

from __future__ import annotations

import argparse
import os
import sys

from obs_ws import OBSClient, OBSWebSocketError, obs_websocket_config


def build_parser() -> argparse.ArgumentParser:
    cfg = obs_websocket_config()
    parser = argparse.ArgumentParser(description="Save the OBS replay buffer once.")
    parser.add_argument("--host", default=os.environ.get("OBS_WS_HOST", "127.0.0.1"))
    parser.add_argument(
        "--port",
        type=int,
        default=int(os.environ.get("OBS_WS_PORT", cfg.get("server_port", 4455))),
    )
    parser.add_argument(
        "--password",
        default=os.environ.get("OBS_WS_PASSWORD", cfg.get("server_password")),
        help="obs-websocket password (default: OBS's own config, else OBS_WS_PASSWORD)",
    )
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument(
        "-q", "--quiet", action="store_true", help="only print the result line"
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    say = (lambda *a: None) if args.quiet else print

    try:
        with OBSClient(
            host=args.host,
            port=args.port,
            password=args.password,
            timeout=args.timeout,
        ) as obs:
            say(
                f"Connected to OBS at {args.host}:{args.port} "
                f"(obs-websocket {obs.websocket_version}, rpc {obs.rpc_version})"
            )

            try:
                status = obs.request("GetReplayBufferStatus")
                active = bool(status.get("outputActive"))
            except OBSWebSocketError:
                active = None  # older/odd builds: just try the save

            if active is False:
                say("Warning: the replay buffer is not running, so OBS will refuse.")
            elif active:
                say("Replay buffer is running.")

            obs.request("SaveReplayBuffer")
            print("Clip saved.")
            return 0

    except OBSWebSocketError as exc:
        print(f"Failed: {exc}")
        if exc.code is not None:
            print(f"(obs-websocket status code {exc.code})")
        return 1 if exc.code is None else 2


if __name__ == "__main__":
    sys.exit(main())
