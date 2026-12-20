#!/usr/bin/env python3
"""Run an agent CLI under a visible supervisor process so herdr-core can
associate its OSC 7577 resume command with a stable, dumpable child of the
terminal shell (Codex marks its own process non-dumpable and invisible to the
app sandbox's /proc)."""
import base64
import hashlib
import os
import re
import signal
import subprocess
import sys
import time

AGENTS = ('codex', 'claude', 'kimi', 'antigravity', 'agy', 'dsh')

def is_web_profile(args):
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == '--profile':
            return i + 1 < len(args) and args[i + 1] == 'web'
        if arg.startswith('--profile='):
            return arg.split('=', 1)[1] == 'web'
        if arg in ('--patch', '--from-default-profile'):
            i += 2
            continue
        if arg.startswith('-'):
            i += 1
            continue
        return arg == 'web'
    return False

def agent_resume_args(agent, sid):
    if agent == 'codex':
        return ['resume', sid]
    if agent == 'claude':
        return ['--resume', sid]
    if agent == 'kimi':
        return ['-S', sid]
    if agent in ('antigravity', 'agy'):
        return ['--conversation', sid]
    return None

def find_real_binary(agent):
    for directory in os.environ.get('PATH', '').split(':'):
        if not directory:
            continue
        candidate = os.path.join(directory, agent)
        if not os.path.isfile(candidate) or not os.access(candidate, os.X_OK):
            continue
        try:
            with open(candidate, 'rb') as f:
                head = f.read(256)
            if b'herdr-app-agent-wrapper' in head or b'agent-supervisor.py' in head:
                continue
        except OSError:
            pass
        return candidate
    return None

def emit_report(argv):
    token = os.environ.get('OSC7577_TOKEN')
    if not token:
        return
    pty = None
    for fd in (1, 2, 0):
        try:
            path = os.readlink(f'/proc/self/fd/{fd}')
            if re.fullmatch(r'/dev/pts/\d+', path):
                pty = path
                break
        except OSError:
            pass
    if not pty:
        return
    parts = [
        f'pid={os.getpid()}',
        f'time={int(time.time())}',
        'argv=' + ','.join(base64.b64encode(a.encode()).decode() for a in argv),
    ]
    cwd = os.getcwd()
    if cwd.startswith('/') and not any(ord(c) < 32 for c in cwd):
        parts.append('cwd=' + base64.b64encode(cwd.encode()).decode())
    body = ':'.join(parts)
    mac = hashlib.sha256(f'{body}:{token}'.encode()).hexdigest()
    try:
        with open(pty, 'wb', buffering=0) as tty:
            tty.write(f'\x1b]7577;{body}:mac={mac}\x07'.encode())
    except OSError:
        pass

def main():
    args = sys.argv[1:]
    if not args or args[0] not in AGENTS:
        sys.stderr.write('usage: agent-supervisor.py <agent> [--herdr-resume <session> | args...]\n')
        return 2
    agent = args[0]
    rest = args[1:]
    report = None
    if agent == 'dsh':
        if rest and rest[0] == '--herdr-resume-web':
            rest = rest[1:]
            if not rest:
                return 2
            report = [sys.executable, os.path.realpath(__file__), 'dsh', '--herdr-resume-web', *rest]
        elif is_web_profile(rest):
            report = [sys.executable, os.path.realpath(__file__), 'dsh', '--herdr-resume-web', *rest]
    elif len(rest) == 2 and rest[0] == '--herdr-resume':
        sid = rest[1]
        resume = agent_resume_args(agent, sid)
        if resume is None:
            return 2
        report = [sys.executable, os.path.realpath(__file__), agent, '--herdr-resume', sid]
        rest = resume
    real_name = 'agy' if agent in ('antigravity', 'agy') else agent
    real = find_real_binary(real_name)
    if real is None:
        sys.stderr.write(f'agent-supervisor: cannot find {real_name} on PATH\n')
        return 127
    if report is not None:
        emit_report(report)
    try:
        child = subprocess.Popen([real, *rest])
    except OSError as error:
        sys.stderr.write(f'agent-supervisor: cannot run {real}: {error}\n')
        return 126
    # The terminal delivers Ctrl+C/Ctrl+\\ to the whole foreground process
    # group. Keep the supervisor alive so the agent owns those interrupts.
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGQUIT, signal.SIG_IGN)
    while True:
        try:
            return child.wait()
        except KeyboardInterrupt:
            continue

if __name__ == '__main__':
    sys.exit(main())
