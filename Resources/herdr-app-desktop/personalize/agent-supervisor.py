#!/usr/bin/env python3
"""Run an agent CLI under a visible supervisor process so herdr-core can
associate its OSC 7577 resume command with a stable, dumpable child of the
terminal shell (Codex marks its own process non-dumpable and invisible to the
app sandbox's /proc).

The supervisor also owns the herdr-app-only agent hooks. Those hooks live at
private paths and register as their own entries, so `herdr integration install`
can rewrite the herdr CLI's shared `herdr-agent-state.sh` without breaking
herdr-app session resume.
"""
import base64
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import time

AGENTS = ('codex', 'claude', 'kimi', 'antigravity', 'agy', 'dsh', 'opencode')
HOOK_AGENTS = ('claude', 'codex', 'antigravity', 'kimi')
HOOK_MARKER = '# managed by herdr-app (agent-hooks)'


def app_dir():
    return os.path.dirname(os.path.abspath(__file__))


def host_home():
    # <home>/.config/herdr-app/agent-supervisor.py
    return os.path.dirname(os.path.dirname(app_dir()))


def python_bin(home):
    candidates = [os.path.join(home, '.harmonybrew', 'bin', 'python3')]
    prefix = os.environ.get('HOMEBREW_PREFIX')
    if prefix:
        candidates.append(os.path.join(prefix, 'bin', 'python3'))
    for candidate in candidates:
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return sys.executable


def read_text(path):
    try:
        with open(path, 'r', encoding='utf-8') as handle:
            return handle.read()
    except FileNotFoundError:
        return None
    except (OSError, UnicodeError):
        return None


def write_text(path, text, mode=None):
    try:
        os.makedirs(os.path.dirname(path), mode=0o755, exist_ok=True)
        if read_text(path) != text:
            with open(path, 'w', encoding='utf-8') as handle:
                handle.write(text)
        if mode is not None:
            os.chmod(path, mode)
    except OSError:
        pass


def load_json(path):
    text = read_text(path)
    if text is None or not text.strip():
        return {}
    try:
        value = json.loads(text)
    except (ValueError, TypeError):
        return None
    return value if isinstance(value, dict) else None


def write_json_if_changed(path, value):
    write_text(path, json.dumps(value, ensure_ascii=False, indent=2) + '\n')


def sh_double_quote(value):
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"').replace('$', '\\$').replace('`', '\\`') + '"'


def shell_single_quote(value):
    return "'" + value.replace("'", "'\\''") + "'"


def hook_script(agent, python, reporter):
    header = f'#!/bin/sh\n{HOOK_MARKER}\n'
    if agent == 'antigravity':
        return header + (
            'if [ "${1:-session}" = "session" ]; then\n'
            f'  {sh_double_quote(python)} {sh_double_quote(reporter)} antigravity || printf \'{{}}\\n\'\n'
            'else\n'
            '  printf \'{}\\n\'\n'
            'fi\n'
            'exit 0\n'
        )
    return header + (
        '[ "${1:-session}" = "session" ] || exit 0\n'
        f'exec {sh_double_quote(python)} {sh_double_quote(reporter)} {agent}\n'
    )


def hook_path(home, agent):
    return os.path.join(home, '.config', 'herdr-app', 'agent-hooks', agent + '.sh')


def hook_command(home, agent):
    return 'bash ' + shell_single_quote(hook_path(home, agent)) + ' session'


def desired_session_entry(command):
    return {'hooks': [{'type': 'command', 'command': command, 'timeout': 10}]}


def entry_has_script(entry, script_path):
    if not isinstance(entry, dict) or not isinstance(entry.get('hooks'), list):
        return False
    for handler in entry['hooks']:
        if isinstance(handler, dict) and isinstance(handler.get('command'), str) and script_path in handler['command']:
            return True
    return False


def ensure_session_hook_json(path, script_path, command):
    data = load_json(path)
    if data is None:
        return None
    hooks = data.get('hooks')
    if hooks is None:
        hooks = {}
        data['hooks'] = hooks
    if not isinstance(hooks, dict):
        return None
    entries = hooks.get('SessionStart')
    if entries is None:
        entries = []
        hooks['SessionStart'] = entries
    if not isinstance(entries, list):
        return None

    desired = desired_session_entry(command)
    cleaned = []
    our_index = None
    inserted = False
    for entry in entries:
        if not isinstance(entry, dict):
            cleaned.append(entry)
            continue
        handlers = entry.get('hooks')
        if not isinstance(handlers, list):
            cleaned.append(entry)
            continue
        matches = [
            i for i, handler in enumerate(handlers)
            if isinstance(handler, dict)
            and isinstance(handler.get('command'), str)
            and script_path in handler['command']
        ]
        if not matches:
            cleaned.append(entry)
            continue
        if len(matches) == len(handlers):
            if not inserted:
                cleaned.append(desired)
                our_index = len(cleaned) - 1
                inserted = True
            continue
        remaining = [handler for i, handler in enumerate(handlers) if i not in matches]
        kept = dict(entry)
        kept['hooks'] = remaining
        cleaned.append(kept)
    if not inserted:
        cleaned.append(desired)
        our_index = len(cleaned) - 1
    hooks['SessionStart'] = cleaned
    write_json_if_changed(path, data)
    return our_index


def toml_header_key(line):
    text = line.strip()
    if not text.startswith('['):
        return None
    array = text.startswith('[[')
    start = 2 if array else 1
    quote = None
    escaped = False
    i = start
    while i < len(text):
        char = text[i]
        if quote:
            if quote == '"' and escaped:
                escaped = False
            elif quote == '"' and char == '\\':
                escaped = True
            elif char == quote:
                quote = None
        elif char in ('"', "'"):
            quote = char
        elif array:
            if char == ']' and i + 1 < len(text) and text[i + 1] == ']':
                return ('array', text[start:i].strip())
        elif char == ']':
            return ('table', text[start:i].strip())
        i += 1
    return None


def ensure_toml_features(lines):
    header_index = None
    for i, line in enumerate(lines):
        if toml_header_key(line) == ('table', 'features'):
            header_index = i
            break
    if header_index is None:
        if lines and lines[-1].strip() != '':
            lines.append('')
        lines.append('[features]')
        lines.append('hooks = true')
        return
    end = len(lines)
    for i in range(header_index + 1, len(lines)):
        if toml_header_key(lines[i]) is not None:
            end = i
            break
    for i in range(header_index + 1, end):
        if re.match(r'^\s*hooks\s*=', lines[i]):
            indent = re.match(r'^(\s*)', lines[i]).group(1)
            lines[i] = indent + 'hooks = true'
            return
    lines.insert(header_index + 1, 'hooks = true')


def section_state_key(header_key):
    prefix = 'hooks.state.'
    if not isinstance(header_key, str) or not header_key.startswith(prefix):
        return None
    try:
        value = json.loads(header_key[len(prefix):])
    except (ValueError, TypeError):
        return None
    return value if isinstance(value, str) else None


def existing_trust_hashes(lines, hooks_path):
    prefix = f'{hooks_path}:session_start:'
    result = {}
    active_index = None
    for line in lines:
        parsed = toml_header_key(line)
        if parsed is not None:
            active_index = None
            if parsed[0] == 'table':
                state_key = section_state_key(parsed[1])
                if state_key and state_key.startswith(prefix):
                    rest = state_key[len(prefix):]
                    if rest.endswith(':0') and rest[:-2].isdigit():
                        active_index = int(rest[:-2])
            continue
        if active_index is not None:
            match = re.match(r'^\s*trusted_hash\s*=\s*"([^"]+)"', line)
            if match:
                result[active_index] = match.group(1)
    return result


def ensure_toml_trust(lines, hooks_path, group_index, trusted_hash):
    state_key = f'{hooks_path}:session_start:{group_index}:0'
    target = 'hooks.state.' + json.dumps(state_key, ensure_ascii=False)
    header_index = None
    for i, line in enumerate(lines):
        if toml_header_key(line) == ('table', target):
            header_index = i
            break
    if header_index is None:
        if lines and lines[-1].strip() != '':
            lines.append('')
        lines.append(f'[{target}]')
        lines.append('enabled = true')
        lines.append('trusted_hash = ' + json.dumps(trusted_hash))
        return
    end = len(lines)
    for i in range(header_index + 1, len(lines)):
        if toml_header_key(lines[i]) is not None:
            end = i
            break
    enabled_index = None
    trusted_index = None
    for i in range(header_index + 1, end):
        if re.match(r'^\s*enabled\s*=', lines[i]):
            enabled_index = i
        elif re.match(r'^\s*trusted_hash\s*=', lines[i]):
            trusted_index = i
    if enabled_index is not None:
        lines[enabled_index] = 'enabled = true'
    else:
        lines.insert(header_index + 1, 'enabled = true')
        if trusted_index is not None and trusted_index >= header_index + 1:
            trusted_index += 1
    if trusted_index is not None:
        lines[trusted_index] = 'trusted_hash = ' + json.dumps(trusted_hash)
    else:
        insert_at = header_index + 2 if header_index + 1 < len(lines) and re.match(r'^\s*enabled\s*=', lines[header_index + 1]) else header_index + 1
        lines.insert(insert_at, 'trusted_hash = ' + json.dumps(trusted_hash))


def ensure_codex_toml(path, hooks_path, entries, group_index, trusted_hash):
    text = read_text(path)
    if text is None:
        text = ''
    if text == '':
        lines = []
    else:
        lines = text.split('\n')
        if text.endswith('\n'):
            lines.pop()
    already_trusted = set(existing_trust_hashes(lines, hooks_path).values())
    ensure_toml_features(lines)
    # `herdr integration install codex` removes and appends its own entry, which
    # shifts our entry and its persisted trust row. Move already-trusted hashes
    # to the new indices; never trust a hook hash that was not trusted before.
    for index, entry in enumerate(entries):
        expected = codex_trust_hash(entry)
        if expected and expected in already_trusted:
            ensure_toml_trust(lines, hooks_path, index, expected)
    ensure_toml_trust(lines, hooks_path, group_index, trusted_hash)
    output = '\n'.join(lines) + ('\n' if lines else '')
    write_text(path, output)


def codex_trust_hash(group):
    if not isinstance(group, dict):
        return None
    handlers = group.get('hooks')
    if not isinstance(handlers, list) or len(handlers) != 1:
        return None
    handler = handlers[0]
    if not isinstance(handler, dict) or handler.get('type') != 'command' or not isinstance(handler.get('command'), str):
        return None
    normalized = {'async': bool(handler.get('async', False)), 'command': handler['command'], 'type': 'command'}
    timeout = handler.get('timeout')
    if isinstance(timeout, (int, float)) and not isinstance(timeout, bool):
        normalized['timeout'] = timeout
    for key in ('statusMessage', 'commandWindows', 'onFailure', 'additionalContextLimit'):
        if handler.get(key) is not None:
            normalized[key] = handler[key]
    if handler.get('includeWorkspaceRoots') is True:
        normalized['includeWorkspaceRoots'] = True
    identity = {'event_name': 'session_start'}
    if isinstance(group.get('matcher'), str):
        identity['matcher'] = group['matcher']
    identity['hooks'] = [normalized]
    serialized = json.dumps(identity, ensure_ascii=False, sort_keys=True, separators=(',', ':'))
    return 'sha256:' + hashlib.sha256(serialized.encode('utf-8')).hexdigest()


def ensure_antigravity_hooks(home):
    path = os.path.join(home, '.gemini', 'config', 'hooks.json')
    data = load_json(path)
    if data is None:
        return
    data['herdr-app'] = {
        'PreInvocation': [
            {'command': hook_command(home, 'antigravity'), 'timeout': 10, 'type': 'command'},
        ],
    }
    write_json_if_changed(path, data)


def ensure_kimi_hooks(home):
    path = os.path.join(home, '.kimi-code', 'config.toml')
    text = read_text(path)
    if text is None:
        text = ''
    block = '\n'.join([
        '# >>> herdr-app kimi resume hook >>>',
        '[[hooks]]',
        'event = "SessionStart"',
        'command = ' + json.dumps(hook_command(home, 'kimi'), ensure_ascii=False),
        'timeout = 10',
        '# <<< herdr-app kimi resume hook <<<',
    ])
    pattern = re.compile(r'(?ms)^# >>> herdr-app kimi resume hook >>>\n.*?^# <<< herdr-app kimi resume hook <<<')
    if pattern.search(text):
        text = pattern.sub(lambda _: block, text, count=1)
    else:
        marker = re.search(r'(?m)^# >>> herdr kimi integration', text)
        if marker:
            text = text[:marker.start()] + block + '\n' + text[marker.start():]
        else:
            if text and not text.endswith('\n'):
                text += '\n'
            if text and not text.endswith('\n\n'):
                text += '\n'
            text += block + '\n'
    write_text(path, text)


def ensure_opencode(home):
    app = app_dir()
    templates = os.path.join(app, 'opencode')
    config = os.path.join(home, '.config', 'opencode')
    for relative in ('herdr-core-resume.js', os.path.join('herdr-core-resume', 'tui.js')):
        content = read_text(os.path.join(templates, relative))
        if content is not None:
            write_text(os.path.join(config, relative), content, 0o644)
    cli_path = os.path.join(config, 'cli.json')
    data = load_json(cli_path)
    if data is not None:
        plugins = data.get('plugins')
        if plugins is None:
            plugins = []
            data['plugins'] = plugins
        if isinstance(plugins, list) and './herdr-core-resume' not in plugins:
            plugins.append('./herdr-core-resume')
        if isinstance(plugins, list):
            write_json_if_changed(cli_path, data)
    tui_path = os.path.join(config, 'tui.jsonc')
    data = load_json(tui_path)
    if data is not None:
        plugins = data.get('plugin')
        if plugins is None:
            plugins = []
            data['plugin'] = plugins
        if isinstance(plugins, list) and './herdr-core-resume.js' not in plugins:
            plugins.append('./herdr-core-resume.js')
        if isinstance(plugins, list):
            write_json_if_changed(tui_path, data)


def ensure_integration():
    home = host_home()
    python = python_bin(home)
    reporter = os.path.join(app_dir(), 'agent-resume.py')
    hooks_dir = os.path.join(app_dir(), 'agent-hooks')
    for agent in HOOK_AGENTS:
        write_text(os.path.join(hooks_dir, agent + '.sh'), hook_script(agent, python, reporter), 0o755)

    claude_path = os.path.join(home, '.claude', 'settings.json')
    ensure_session_hook_json(claude_path, hook_path(home, 'claude'), hook_command(home, 'claude'))

    codex_path = os.path.join(home, '.codex', 'hooks.json')
    codex_command = hook_command(home, 'codex')
    codex_index = ensure_session_hook_json(codex_path, hook_path(home, 'codex'), codex_command)
    if codex_index is not None:
        codex_data = load_json(codex_path) or {}
        entries = (codex_data.get('hooks') or {}).get('SessionStart') or []
        ensure_codex_toml(
            os.path.join(home, '.codex', 'config.toml'),
            codex_path,
            entries,
            codex_index,
            codex_trust_hash(desired_session_entry(codex_command)),
        )

    ensure_antigravity_hooks(home)
    ensure_kimi_hooks(home)
    ensure_opencode(home)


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
    if args and args[0] == '--ensure':
        ensure_integration()
        return 0
    if not args or args[0] not in AGENTS:
        sys.stderr.write('usage: agent-supervisor.py <agent> [--herdr-resume <session> | args...]\n')
        return 2
    try:
        ensure_integration()
    except Exception:
        pass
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
