#!/usr/bin/env python3
"""Connect authenticated local Herdr clients to Harbor's private core socket."""

import base64
import hmac
import os
from pathlib import Path
import secrets
import signal
import socket
import socketserver
import sys
import threading


def save(path, value):
    temporary = path.with_name(f".{path.name}.{secrets.token_hex(8)}")
    # Both HAPs reach user storage through the file-manager group.
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o660)
    try:
        with os.fdopen(fd, "w") as file:
            file.write(value + "\n")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def proof(key, role, client_nonce, server_nonce):
    message = b"herdr-harbor-v1 " + b" ".join((role, client_nonce, server_nonce))
    return base64.standard_b64encode(hmac.digest(key, message, "sha256"))


def authenticate(connection, reader, key):
    client_nonce = reader.readline(64).strip()
    try:
        if len(base64.b64decode(client_nonce, validate=True)) != 16:
            return False
    except ValueError:
        return False
    server_nonce = base64.standard_b64encode(secrets.token_bytes(16))
    response = proof(key, b"server", client_nonce, server_nonce)
    connection.sendall(server_nonce + b" " + response + b"\n")
    answer = reader.readline(64).strip()
    return hmac.compare_digest(answer, proof(key, b"client", client_nonce, server_nonce))


def forward(reader, destination):
    try:
        while chunk := reader.read1(65536):
            destination.sendall(chunk)
    except OSError:
        pass
    finally:
        try:
            destination.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass


class Client(socketserver.StreamRequestHandler):
    timeout = 3

    def handle(self):
        connection = self.request
        try:
            if not authenticate(connection, self.rfile, self.server.key):
                return
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as core:
                core.settimeout(self.timeout)
                try:
                    core.connect(self.server.core_socket)
                except OSError:
                    connection.sendall(b"ERR\n")
                    return
                connection.sendall(b"OK\n")
                core.settimeout(None)
                connection.settimeout(None)
                with core.makefile("rb") as replies:
                    upload = threading.Thread(target=forward, args=(self.rfile, core), daemon=True)
                    upload.start()
                    forward(replies, connection)
                    upload.join()
        except OSError:
            pass


class Bridge(socketserver.ThreadingTCPServer):
    daemon_threads = True
    request_queue_size = 16

    def __init__(self, core_socket, key):
        self.core_socket = core_socket
        self.key = key
        self.clients = threading.BoundedSemaphore(32)
        super().__init__(("127.0.0.1", 0), Client)

    def process_request(self, request, client_address):
        if not self.clients.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.clients.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.clients.release()


def terminate(_signal, _frame):
    raise SystemExit(0)


def main(core_socket):
    os.umask(0o007)
    config = Path.home() / ".config/herdr-app"
    config.mkdir(parents=True, exist_ok=True)
    key_file = config / "harbor-token"
    if not key_file.exists():
        save(key_file, secrets.token_hex(32))
    key = key_file.read_bytes().strip()
    if len(key) != 64 or any(byte not in b"0123456789abcdef" for byte in key):
        raise ValueError("invalid Harbor bridge token")

    signal.signal(signal.SIGTERM, terminate)
    with Bridge(core_socket, key) as bridge:
        endpoint = config / "harbor-port"
        port = str(bridge.server_address[1])
        save(endpoint, port)
        try:
            bridge.serve_forever()
        finally:
            if endpoint.is_file() and endpoint.read_text().strip() == port:
                endpoint.unlink(missing_ok=True)


if __name__ == "__main__":
    main(sys.argv[1])
