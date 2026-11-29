#!/usr/bin/env python3
"""Host-side hdc proxy for the Herdr HAP.

Herdr's core runs inside the Harbor HAP sandbox, which does not mount the
host's `/data/hdc/hdc_debug/hdc_server` Unix socket. This helper runs as the
host user (normally from hishell's startup) and executes `hdc` on the core's
behalf over loopback. It only ever runs `hdc`, not arbitrary commands.

Config: `~/.config/herdr-app/hdc-proxy.json` (port and token). The Herdr
`hdc` wrapper in `~/.config/herdr-app/bin/hdc` reads the same file.
"""
import base64
import hmac
import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import threading
import time

CONFIG_DIR = os.path.join(os.path.expanduser("~"), ".config", "herdr-app")
CONFIG = os.path.join(CONFIG_DIR, "hdc-proxy.json")
LOG = os.path.join(CONFIG_DIR, "hdc-proxy.log")
DEFAULT_PORT = 8766
MAX_TIMEOUT = 600
AUTH = b"HERDR-HDC "


def log(message):
    try:
        os.makedirs(CONFIG_DIR, exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as handle:
            handle.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {message}\n")
    except OSError:
        pass


def load_config():
    try:
        with open(CONFIG, encoding="utf-8") as handle:
            config = json.load(handle)
        if isinstance(config.get("port"), int) and isinstance(config.get("token"), str):
            return config
    except (OSError, ValueError):
        pass
    config = {"port": DEFAULT_PORT, "token": secrets.token_hex(32)}
    write_config(config)
    return config


def write_config(config):
    os.makedirs(CONFIG_DIR, exist_ok=True)
    with open(CONFIG, "w", encoding="utf-8") as handle:
        json.dump(config, handle)
    try:
        os.chmod(CONFIG, 0o660)
    except OSError:
        pass


def healthy(config):
    try:
        with socket.create_connection(("127.0.0.1", config["port"]), timeout=1) as conn:
            conn.sendall(AUTH + config["token"].encode() + b"\n")
            return conn.recv(16) == b"OK\n"
    except OSError:
        return False


def respond(conn, payload):
    conn.sendall((json.dumps(payload) + "\n").encode())


def handle(conn, config):
    try:
        reader = conn.makefile("rb")
        line = reader.readline(4096)
        if not line.startswith(AUTH) or not hmac.compare_digest(
            line[len(AUTH) :].strip(), config["token"].encode()
        ):
            conn.sendall(b"DENIED\n")
            return
        conn.sendall(b"OK\n")
        request = json.loads(reader.readline())
        argv = request.get("argv") or []
        if not isinstance(argv, list) or not all(isinstance(arg, str) for arg in argv):
            raise ValueError("argv must be a list of strings")
        cwd = request.get("cwd")
        if not isinstance(cwd, str) or not os.path.isdir(cwd):
            cwd = None
        timeout = min(max(float(request.get("timeout") or 120), 1), MAX_TIMEOUT)
        hdc = os.environ.get("HERDR_HDC_BIN") or shutil.which("hdc")
        if not hdc:
            raise RuntimeError("hdc is not on PATH and HERDR_HDC_BIN is unset")
        completed = subprocess.run(
            [hdc, *argv],
            cwd=cwd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
        respond(
            conn,
            {
                "code": completed.returncode,
                "stdout": base64.b64encode(completed.stdout).decode(),
                "stderr": base64.b64encode(completed.stderr).decode(),
            },
        )
    except Exception as error:  # noqa: BLE001 - report every failure to the client
        try:
            respond(conn, {"error": str(error)})
        except OSError:
            pass
    finally:
        conn.close()


def serve(config):
    for offset in range(10):
        port = config["port"] + offset
        if port > 65535:
            break
        server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            server.bind(("127.0.0.1", port))
        except OSError:
            server.close()
            continue
        server.listen(16)
        if port != config["port"]:
            config = {"port": port, "token": config["token"]}
            write_config(config)
        log(f"listening on 127.0.0.1:{port}")
        while True:
            conn, _ = server.accept()
            threading.Thread(target=handle, args=(conn, config), daemon=True).start()


def main():
    if "--help" in sys.argv[1:] or "-h" in sys.argv[1:]:
        print("usage: herdr-hdc-proxyd [--ensure]")
        return 0
    config = load_config()
    if "--ensure" in sys.argv[1:] and healthy(config):
        return 0
    log("starting")
    try:
        serve(config)
    except KeyboardInterrupt:
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
