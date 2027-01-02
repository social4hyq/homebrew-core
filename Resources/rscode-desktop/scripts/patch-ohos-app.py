#!/usr/bin/env python3
"""Apply OpenHarmony runtime fixes to the staged RSCode app tree.

Bun reports process.platform == "openharmony" (rather than "linux"), which
TypeScript's tsserver rejects in getGlobalTypingsCacheLocation().  The bundled
@vscode/spdlog native addon is not built for OpenHarmony; replace it with a
small JS logger so the extension host does not spam binding errors.
"""

import sys
from pathlib import Path


SPDLOG_FALLBACK = """// OpenHarmony spdlog fallback: @vscode/spdlog has no native addon for OHOS.
const path = require('path');
const fs = require('fs');
let spdlog = null;
try {
  spdlog = require('bindings')('spdlog');
} catch (_) {
  spdlog = null;
}

class FallbackLogger {
  constructor(name, filepath) {
    this.name = name;
    this.filepath = filepath;
    this.level = 2;
    this.pattern = '';
  }
  setLevel(level) { this.level = level; }
  setPattern(pattern) { this.pattern = pattern; }
  clearFormatters() {}
  flush() {}
  drop() {}
  trace(message) { this._write('trace', 1, message); }
  debug(message) { this._write('debug', 2, message); }
  info(message) { this._write('info', 3, message); }
  warn(message) { this._write('warning', 4, message); }
  error(message) { this._write('error', 5, message); }
  critical(message) { this._write('critical', 5, message); }
  _write(label, level, message) {
    if (level < this.level + 1) return;
    try {
      fs.mkdirSync(path.dirname(this.filepath), { recursive: true });
      fs.appendFileSync(this.filepath, `${new Date().toISOString()} [${label}] ${message}\\n`);
    } catch (_) {}
  }
}

exports.version = spdlog ? spdlog.version : '0.0.0-fallback';
exports.setLevel = spdlog ? spdlog.setLevel : () => {};
exports.setFlushOn = spdlog ? spdlog.setFlushOn : () => {};
exports.Logger = spdlog ? spdlog.Logger : FallbackLogger;

function createLogger(loggerType, name, filepath, maxFileSize, maxFiles) {
  if (spdlog) {
    return Promise.resolve().then(async () => {
      await require('mkdirp')(path.dirname(filepath));
      return new spdlog.Logger(loggerType, name, filepath, maxFileSize, maxFiles);
    });
  }
  return Promise.resolve(new FallbackLogger(name, filepath));
}
function createRotatingLogger(name, filepath, maxFileSize, maxFiles) {
  return createLogger('rotating', name, filepath, maxFileSize, maxFiles);
}
function createAsyncRotatingLogger(name, filepath, maxFileSize, maxFiles) {
  return createLogger('rotating_async', name, filepath, maxFileSize, maxFiles);
}
exports.createRotatingLogger = createRotatingLogger;
exports.createAsyncRotatingLogger = createAsyncRotatingLogger;
"""


def patch_tsserver(root: Path) -> int:
    patterns = [
        "extensions/node_modules/typescript/lib/_tsserver.js",
        "extensions/*/node_modules/typescript/lib/_tsserver.js",
        "node_modules/.pnpm/typescript@*/node_modules/typescript/lib/_tsserver.js",
    ]
    old = '      case "linux":\n      case "android": {'
    new = '      case "linux":\n      case "openharmony":\n      case "android": {'
    count = 0
    for pattern in patterns:
        for path in root.glob(pattern):
            text = path.read_text(encoding="utf-8")
            if 'case "openharmony":' in text:
                count += 1
                continue
            if old not in text:
                raise SystemExit(f"missing platform switch in {path}")
            path.write_text(text.replace(old, new, 1), encoding="utf-8")
            count += 1
    if count == 0:
        raise SystemExit("no TypeScript _tsserver.js found to patch")
    return count


def patch_spdlog(root: Path) -> int:
    patterns = [
        "node_modules/@vscode/spdlog/index.js",
        "node_modules/.pnpm/@vscode+spdlog@*/node_modules/@vscode/spdlog/index.js",
    ]
    count = 0
    for pattern in patterns:
        for path in root.glob(pattern):
            text = path.read_text(encoding="utf-8")
            if "OpenHarmony spdlog fallback" not in text:
                path.write_text(SPDLOG_FALLBACK, encoding="utf-8")
            count += 1
    if count == 0:
        raise SystemExit("no @vscode/spdlog/index.js found to patch")
    return count


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch-ohos-app.py <app-root>")
    root = Path(sys.argv[1])
    ts_count = patch_tsserver(root)
    spdlog_count = patch_spdlog(root)
    print(f"patched {ts_count} tsserver file(s) and {spdlog_count} spdlog file(s)")


if __name__ == "__main__":
    main()
