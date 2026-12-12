#!/usr/bin/env python3
"""Drive the OHOS Herdr window through its shared app configuration directory."""
import argparse
import json
import math
import os
import secrets
from pathlib import Path
import sys
import tempfile
import time
import uuid

DEFAULT_TIMEOUT = 5.0
SHOT_TIMEOUT = 35.0
POLL_INTERVAL = 0.05


def fail(message):
    print(f"herdr-app: {message}", file=sys.stderr)
    sys.exit(1)


def build_command(argv):
    """Mirror control.rs::client's arg shapes: do/ls/status/commands/shot/feedback."""
    if not argv:
        fail("usage: herdr-app do|ls|status|commands|shot|feedback ...")
    verb, *rest = argv
    if verb == "commands" and not rest:
        # commands is served locally by the upstream control.rs listing; the app
        # answer is identical, so keep it on the same path as the rest.
        return {"commands": True}
    if verb == "status" and not rest:
        return {"status": True}
    if verb == "ls" and not rest:
        return {"ls": True}
    if verb == "shot" and len(rest) <= 1:
        path = os.path.abspath(rest[0] if rest else "herdr-shot.png")
        if not path.lower().endswith(".png"):
            fail("screenshot path must end in .png")
        return {"shot": path}
    if verb == "feedback" and len(rest) == 1:
        return {"do": "app.feedback", "args": {"message": rest[0], "from": "agent"}}
    if verb == "do" and rest:
        return {"do": rest[0], "args": parse_args(rest[1:])}
    fail("usage: herdr-app do <command> [--arg value ... | json] | ls | status | commands | shot [file.png]")


def parse_args(rest):
    """`--name value --argv '[...]'` or one JSON object; values that parse as JSON are JSON."""
    if not rest:
        return {}
    if len(rest) == 1 and rest[0].lstrip().startswith(("{", "[")):
        try:
            value = json.loads(rest[0])
        except ValueError as error:
            fail(f"bad JSON arguments: {error}")
        if not isinstance(value, dict):
            fail("JSON arguments must be an object")
        return value
    args = {}
    i = 0
    while i < len(rest):
        item = rest[i]
        if not item.startswith("--") or item == "--":
            fail(f"expected --name, got {item!r}")
        key = item[2:]
        if not key:
            fail("empty argument name")
        if i + 1 >= len(rest):
            fail(f"missing value for --{key}")
        raw = rest[i + 1]
        try:
            args[key] = json.loads(raw)
        except ValueError:
            args[key] = raw
        i += 2
    return args


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--timeout", type=float, default=None)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    opts = parser.parse_args()
    directory = Path(os.environ.get("HERDR_APP_STATE", "~/.config/herdr-app")).expanduser()
    token_file = directory / "control-token"
    try:
        try:
            with token_file.open("x", encoding="ascii") as handle:
                os.fchmod(handle.fileno(), 0o660)
                handle.write(secrets.token_hex(32))
        except FileExistsError:
            pass
        token = token_file.read_text(encoding="ascii").strip()
        if len(token) != 64:
            fail("window control token is incomplete; retry the command")
    except (OSError, UnicodeError) as error:
        fail(f"cannot read or initialize window control token: {error}")
    cmd = build_command(opts.command)
    timeout = opts.timeout if opts.timeout is not None else (SHOT_TIMEOUT if "shot" in cmd else DEFAULT_TIMEOUT)
    if not math.isfinite(timeout) or not 0 < timeout <= 300:
        fail("timeout must be greater than zero and at most 300 seconds")
    rid = uuid.uuid4().hex
    request = directory / f"control-request-{rid}.json"
    response = directory / f"control-reply-{rid}.json"
    temporary = None
    try:
        deadline = time.monotonic() + timeout
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=directory, prefix=".control-", delete=False) as handle:
            temporary = Path(handle.name)
            os.fchmod(handle.fileno(), 0o660)
            json.dump({"id": rid, "token": token, "cmd": cmd,
                       "expires": int((time.time() + timeout) * 1000)}, handle)
        temporary.replace(request)
        while time.monotonic() < deadline:
            try:
                answer = json.loads(response.read_text(encoding="utf-8"))["reply"]
            except FileNotFoundError:
                time.sleep(POLL_INTERVAL)
                continue
            print(json.dumps(answer, indent=2, ensure_ascii=False))
            if "shot" in cmd and isinstance(answer, dict) and answer.get("path"):
                print(answer["path"])
            return 1 if isinstance(answer, dict) and "error" in answer else 0
        fail("the desktop window did not answer the control request")
    except (OSError, ValueError, KeyError) as error:
        fail(f"window control mailbox: {error}")
    finally:
        for path in (temporary, request, response):
            if path is not None:
                try:
                    path.unlink(missing_ok=True)
                except OSError:
                    pass


if __name__ == "__main__":
    sys.exit(main())
