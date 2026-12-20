#!/usr/bin/env python3
"""Report terminal program resume commands to herdr-core over OSC 7577."""
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import time

LOG = '/tmp/herdr-agent-resume.log' if os.environ.get('HERDR_AGENT_RESUME_LOG') else None
def log(*a):
    if not LOG:
        return
    try:
        with open(LOG, 'a') as f:
            f.write(f'{time.time():.3f} ' + ' '.join(str(x) for x in a) + '\n')
    except Exception:
        pass

SHELLS = {'sh', 'bash', 'dash', 'zsh', 'fish', 'ash', 'busybox'}

def read_cmd(pid):
    try:
        return open(f'/proc/{pid}/cmdline', 'rb').read().replace(b'\0', b' ').decode('utf-8', 'replace').strip()
    except Exception:
        return ''

def read_comm(pid):
    try:
        return open(f'/proc/{pid}/comm').read().strip()
    except Exception:
        return ''

def read_env(pid):
    try:
        env = {}
        for item in open(f'/proc/{pid}/environ', 'rb').read().split(b'\0'):
            if b'=' in item:
                k, v = item.split(b'=', 1)
                env[k.decode('utf-8', 'replace')] = v.decode('utf-8', 'replace')
        return env
    except Exception:
        return {}

def pty_of(pid):
    for fd in (1, 2, 0):
        try:
            p = os.readlink(f'/proc/{pid}/fd/{fd}')
            if re.fullmatch(r'/dev/pts/\d+', p):
                return p
        except Exception:
            pass
    return None

def alive(pid):
    if not isinstance(pid, int) or pid <= 1:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except Exception:
        return False

def send_frame(pty, body, token):
    mac = hashlib.sha256(f'{body}:{token}'.encode()).hexdigest()
    frame = f'\x1b]7577;{body}:mac={mac}\x07'.encode()
    with open(pty, 'wb', buffering=0) as tty:
        tty.write(frame)

def matches_agent(agent, cmd, comm):
    cmd_l = cmd.lower()
    comm_l = comm.lower()
    if comm_l in SHELLS:
        return False
    if 'agent-resume.py' in cmd_l or 'report-session.py' in cmd_l or 'herdr-agent-state' in cmd_l:
        return False
    if agent == 'codex':
        return comm_l == 'codex' or re.search(r'(^|[/\s])codex(\s|$)', cmd_l) is not None
    if agent == 'claude':
        return comm_l == 'claude' or re.search(r'(^|[/\s])claude(-code)?(\s|$)', cmd_l) is not None
    if agent == 'kimi':
        return ('kimi' in cmd_l and comm_l not in SHELLS) or comm_l in ('kimi', 'kimi-code')
    if agent in ('antigravity', 'agy'):
        return comm_l in ('agy', 'antigravity') or re.search(r'(^|[/\s])agy(\s|$)', cmd_l) is not None
    return False

def session_id_of(agent, payload):
    value = None
    if agent in ('antigravity', 'agy'):
        value = payload.get('conversationId') or payload.get('conversation_id')
    elif agent == 'kimi':
        value = payload.get('session_id') or payload.get('sessionId')
        if not value and isinstance(payload.get('session'), dict):
            value = payload['session'].get('id') or payload['session'].get('session_id')
    else:
        value = payload.get('session_id') or payload.get('sessionId')
    if not isinstance(value, str):
        return None
    value = value.strip()
    if not value or len(value) > 256 or any(ord(c) < 32 or ord(c) == 127 for c in value):
        return None
    return value

def resume_argv(agent, sid, home):
    bindir = os.path.join(home, '.harmonybrew', 'bin')
    if agent == 'codex':
        return [os.path.join(bindir, 'codex'), 'resume', sid], None
    if agent == 'claude':
        return ['/bin/env', 'HOMEBREW_PREFIX=' + os.path.join(home, '.harmonybrew'), os.path.join(bindir, 'claude'), '--resume', sid], None
    if agent == 'kimi':
        return [os.path.join(bindir, 'kimi'), '-S', sid], None
    if agent in ('antigravity', 'agy'):
        return [os.path.join(bindir, 'agy'), '--conversation', sid], None
    return None, None

def report(agent, payload, raw):
    home = os.path.expanduser('~')
    sid = session_id_of(agent, payload)
    argv, _ = resume_argv(agent, sid, home) if sid else (None, None)
    if not argv:
        log('no session', agent)
        return
    tid = os.environ.get('HC_TERMINAL_ID') or ''
    env_token = os.environ.get('OSC7577_TOKEN')
    ppid = os.getppid()
    log('start', agent, 'sid', sid, 'tid', tid, 'token', bool(env_token), 'ppid', ppid, 'payload', json.dumps(payload)[:300])

    # Find visible processes belonging to this terminal. The supervisor wrapper
    # keeps a dumpable process under the terminal shell even when an agent
    # (Codex) marks its own process non-dumpable and invisible under hidepid.
    candidates = []
    for entry in os.listdir('/proc'):
        if not entry.isdigit():
            continue
        pid = int(entry)
        env = read_env(pid)
        if not env:
            continue
        same_tid = bool(tid) and env.get('HC_TERMINAL_ID') == tid
        same_token = bool(env_token) and env.get('OSC7577_TOKEN') == env_token
        if not (same_tid or same_token):
            continue
        token = env.get('OSC7577_TOKEN')
        if not token:
            continue
        candidates.append((pid, read_cmd(pid), read_comm(pid), token, pty_of(pid)))
    if not candidates:
        log('no candidates')
        return
    log('candidates', [(p, c[:60], comm, bool(pty)) for p, c, comm, _, pty in candidates[:12]])

    owner = None
    token = None
    pty = None
    supervised = False
    # 1. A visible herdr-agent-supervisor wrapping the agent (used for Codex,
    # whose process marks itself non-dumpable and invisible under hidepid).
    for pid, cmd, comm, tok, tty in candidates:
        if 'agent-supervisor.py' in cmd and agent in cmd.split():
            owner, token, pty = pid, tok, tty or pty
            supervised = True
            break
    if supervised:
        supervisor = os.path.join(home, '.config', 'herdr-app', 'agent-supervisor.py')
        argv = [sys.executable, supervisor, agent, '--herdr-resume', sid]
        if pty is None:
            for pid, cmd, comm, tok, tty in candidates:
                if comm in SHELLS and tty:
                    pty = tty
                    break
    # 2. The agent process itself, when it is visible and dumpable.
    if owner is None:
        for pid, cmd, comm, tok, tty in candidates:
            if pid != ppid and matches_agent(agent, cmd, comm) and tty:
                owner, token, pty = pid, tok, tty
                break
    # 3. Otherwise the visible terminal shell (whose pid is the terminal root).
    if owner is None:
        for pid, cmd, comm, tok, tty in candidates:
            if comm in SHELLS and tty:
                owner, token, pty = pid, tok, tty
                break
    if owner is None:
        for pid, cmd, comm, tok, tty in candidates:
            if tty:
                owner, token, pty = pid, tok, tty
                break
    if owner is None:
        log('no owner')
        return

    cwd = payload.get('cwd')
    if not isinstance(cwd, str) or not cwd.startswith('/') or not os.path.isdir(cwd):
        cwd = None
    parts = [f'pid={owner}', f'time={int(time.time())}', 'argv=' + ','.join(base64.b64encode(a.encode()).decode() for a in argv)]
    if cwd and not any(ord(c) < 32 for c in cwd):
        parts.append('cwd=' + base64.b64encode(cwd.encode()).decode())
    body = ':'.join(parts)
    try:
        send_frame(pty, body, token)
        log('sent', owner, pty, argv)
    except Exception as e:
        log('send err', repr(e))
        return

    # If the agent itself is not the owner (Codex is hidden from /proc), watch
    # its pid and clear the report when it exits normally while the shell lives.
    if owner != ppid and not supervised:
        agent_pid = ppid
        try:
            subprocess.Popen(
                [sys.executable, os.path.abspath(__file__), '--watch', str(owner), str(agent_pid), str(owner), token, pty],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                start_new_session=True, close_fds=True,
            )
            log('watcher spawned', agent_pid, owner)
        except Exception as e:
            log('watch spawn err', repr(e))

def watch(owner, agent, root, token, pty):
    deadline = time.time() + 24 * 3600
    gone_since = None
    while time.time() < deadline:
        if not alive(root):
            return
        if alive(agent):
            gone_since = None
        else:
            if gone_since is None:
                gone_since = time.time()
            elif time.time() - gone_since >= 3.0:
                if alive(root):
                    try:
                        send_frame(pty, f'pid={owner}:time={int(time.time())}:clear=1', token)
                    except Exception:
                        pass
                return
        time.sleep(1.0)

def main():
    if len(sys.argv) >= 2 and sys.argv[1] == '--watch':
        _, _, owner, agent, root, token, pty = sys.argv[:7]
        watch(int(owner), int(agent), int(root), token, pty)
        return
    agent = sys.argv[1] if len(sys.argv) > 1 else ''
    if agent == 'agy':
        agent = 'antigravity'
    raw = ''
    try:
        raw = sys.stdin.read()
    except Exception:
        pass
    try:
        payload = json.loads(raw) if raw.strip() else {}
    except Exception:
        payload = {}
    if not isinstance(payload, dict):
        payload = {}
    try:
        if agent in ('codex', 'claude', 'kimi', 'antigravity'):
            if agent == 'claude' and payload.get('agent_id'):
                return
            event = payload.get('hook_event_name') or payload.get('event')
            # Only session starts carry the id; other lifecycle hooks exit quietly.
            if event not in (None, 'SessionStart', 'SessionStartHook', 'PreInvocation'):
                log('skip event', event)
                return
            try:
                report(agent, payload, raw)
            except Exception as e:
                log('report err', repr(e))
    finally:
        if agent == 'antigravity':
            sys.stdout.write('{}\n')

if __name__ == '__main__':
    main()
