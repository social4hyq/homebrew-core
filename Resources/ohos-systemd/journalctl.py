#!/usr/bin/env python3
"""journalctl — log reader for ohos-systemd user units."""

import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from systemd_common import discover_units, get_paths, normalize_unit_name, resolve_log_path  # noqa: E402

HELP = """journalctl [OPTIONS...]

View logs for ohos-systemd user units.

Options:
  --user              Show user unit logs (default)
  -u, --unit=UNIT     Show logs for the specified unit
  -n, --lines=N       Number of journal entries to show (default: 50)
  -f, --follow        Follow the journal
  --no-pager          Do not pipe output into a pager
  -h, --help          Show this help
"""


def _parse_args(argv):
    unit = None
    lines = 50
    follow = False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("-h", "--help"):
            print(HELP)
            sys.exit(0)
        elif a in ("--user", "--no-pager"):
            pass
        elif a in ("-u", "--unit") and i + 1 < len(argv):
            i += 1
            unit = argv[i]
        elif a.startswith("--unit="):
            unit = a.split("=", 1)[1]
        elif a in ("-n", "--lines") and i + 1 < len(argv):
            i += 1
            lines = int(argv[i])
        elif a.startswith("--lines="):
            lines = int(a.split("=", 1)[1])
        elif a in ("-f", "--follow"):
            follow = True
        i += 1
    return unit, lines, follow


def _tail_lines(path, n):
    if not path.is_file():
        return []
    content = path.read_text(encoding="utf-8", errors="replace").splitlines()
    return content[-n:] if n > 0 else content


def main(argv=None):
    unit_arg, lines, follow = _parse_args(sys.argv[1:] if argv is None else argv)
    paths = get_paths()
    if unit_arg:
        name = normalize_unit_name(unit_arg)
        units = discover_units()
        if name in units:
            log_path = resolve_log_path(units[name], paths)
        else:
            log_path = paths["log_dir"] / f"{name}.log"
    else:
        log_path = paths["daemon_log"]

    if not log_path.is_file():
        print(f"-- No entries ({log_path}) --")
        if not follow:
            return 0

    for line in _tail_lines(log_path, lines):
        print(line)

    if not follow:
        return 0

    try:
        while not log_path.is_file():
            time.sleep(0.2)
        with open(log_path, "r", encoding="utf-8", errors="replace") as f:
            f.seek(0, 2)
            while True:
                line = f.readline()
                if line:
                    sys.stdout.write(line)
                    sys.stdout.flush()
                else:
                    time.sleep(0.2)
    except KeyboardInterrupt:
        return 0


if __name__ == "__main__":
    sys.exit(main())
