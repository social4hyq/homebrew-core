'use strict';

// OpenHarmony command-line entry for the VSCodium HAP. The HAP shell has no standalone Electron
// executable, so requests are handed off through small JSON files in the shared HOME directory and
// delivered with `aa start -U vscodium://ohos-cli/<id>` (handled by the main-process URL bridge).

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const VERSION = '@@VERSION@@';
const COMMIT = '@@COMMIT@@';
const BUNDLE_ID = 'com.social4hyq.vscodium';
const ABILITY_NAME = 'EntryAbility';
const SPOOL_DIR = path.join(process.env.HOME || os.homedir(), '.cache', 'vscodium-cli');

const EXTENSION_FLAGS = new Set([
  '--install-extension',
  '--uninstall-extension',
  '--list-extensions',
  '--update-extensions',
  '--locate-extension',
  '--install-source',
  '--show-versions',
  '--category',
]);

const VALUE_OPTIONS = new Set([
  '--profile',
  '--locale',
  '--user-data-dir',
  '--extensions-dir',
  '--category',
  '--window-title',
  '--log',
  '--log-level',
  '--screenshot',
  '--telemetry',
]);

function printHelp() {
  console.log(`VSCodium ${VERSION}

Usage: codium [options] [paths...]

Options
  -d --diff <file> <file>                    Compare two files with each other.
  -m --merge <path1> <path2> <base> <result> Perform a three-way merge.
  -a --add <folder>                          Add folder(s) to the last active window.
  -g --goto <file:line[:character]>          Open a file at the given line and character.
  -n --new-window                            Force to open a new window.
  -r --reuse-window                          Force to open a file or folder in an already opened window.
  -w --wait                                  Wait for the files to be closed before returning.
     --list-extensions [--show-versions]     List installed extensions.
     --install-extension <id|vsix>           Install an extension from Open VSX or a VSIX file.
     --uninstall-extension <id>              Uninstall an extension.
     --update-extensions                     Update installed extensions.
     --locate-extension <id>                 Print the path of an installed extension.
     --open-url                              Open URLs in the editor.
     --version                               Print version.
     --status                                Print status of the running VSCodium instance.
  -                                           Read content from standard input.`);
}

function arch() {
  return process.arch === 'arm64' || process.arch === 'aarch64' ? 'arm64' : process.arch;
}

function ensureSpoolDir() {
  fs.mkdirSync(SPOOL_DIR, { recursive: true });
  try {
    fs.chmodSync(SPOOL_DIR, 0o777);
  } catch {
    // Shared storage FUSE may remap permissions.
  }
}

function aaBinary() {
  for (const candidate of ['/bin/aa', '/system/bin/aa', '/usr/bin/aa']) {
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  return 'aa';
}

function dispatchUrl(url) {
  const res = spawnSync(aaBinary(), ['start', '-a', ABILITY_NAME, '-b', BUNDLE_ID, '-U', url], {
    encoding: 'utf8',
    timeout: 30000,
  });
  if (res.error) {
    return { ok: false, error: String(res.error) };
  }
  if (res.status !== 0) {
    return { ok: false, error: (res.stderr || res.stdout || `aa exited ${res.status}`).trim() };
  }
  return { ok: true };
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function isExtensionCommand(args) {
  return args.some((arg) => {
    const name = arg.includes('=') ? arg.slice(0, arg.indexOf('=')) : arg;
    return EXTENSION_FLAGS.has(name);
  });
}

function absolutizeTarget(token, cwd) {
  if (token.includes('://')) {
    return token;
  }
  const match = token.match(/^(.*?)(:\d+(?::\d+)?)$/);
  if (match) {
    return path.resolve(cwd, match[1]) + match[2];
  }
  return path.resolve(cwd, token);
}

function prepareOpenArgs(rawArgs, cwd) {
  const args = [...rawArgs];
  const cleanups = [];
  const stdinIndex = args.indexOf('-');
  if (stdinIndex >= 0 && !process.stdin.isTTY) {
    const data = fs.readFileSync(0);
    const tmp = path.join(SPOOL_DIR, `stdin-${crypto.randomUUID()}`);
    fs.writeFileSync(tmp, data, { mode: 0o666 });
    args.splice(stdinIndex, 1, tmp);
    args.push('--skip-add-to-recently-opened');
    cleanups.push(tmp);
  }

  let waitMarker = null;
  if (args.includes('--wait') || args.includes('-w')) {
    waitMarker = path.join(SPOOL_DIR, `wait-${crypto.randomUUID()}`);
    fs.writeFileSync(waitMarker, '', { mode: 0o666 });
    args.push('--waitMarkerFilePath', waitMarker);
  }

  const out = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--') {
      out.push(a, ...args.slice(i + 1).map((p) => (p === '-' ? p : absolutizeTarget(p, cwd))));
      break;
    }
    const eq = a.indexOf('=');
    if (eq > 0) {
      const key = a.slice(0, eq);
      const val = a.slice(eq + 1);
      if ((key === '--goto' || key === '-g') || VALUE_OPTIONS.has(key) && !['--profile', '--locale', '--category', '--log', '--log-level'].includes(key)) {
        out.push(`${key}=${absolutizeTarget(val, cwd)}`);
      } else {
        out.push(a);
      }
      continue;
    }
    if (a === '--goto' || a === '-g' || VALUE_OPTIONS.has(a)) {
      out.push(a);
      if (i + 1 < args.length) {
        const val = args[++i];
        if (a === '--profile' || a === '--locale' || a === '--category' || a === '--log' || a === '--log-level') {
          out.push(val);
        } else {
          out.push(absolutizeTarget(val, cwd));
        }
      }
      continue;
    }
    if (a.startsWith('-')) {
      out.push(a);
      continue;
    }
    out.push(absolutizeTarget(a, cwd));
  }

  return { args: out, waitMarker, cleanups };
}

async function runExtensionCommand(rawArgs) {
  const id = crypto.randomUUID();
  const reqPath = path.join(SPOOL_DIR, `${id}.json`);
  const resPath = path.join(SPOOL_DIR, `${id}.result.json`);
  try {
    fs.mkdirSync(SPOOL_DIR, { recursive: true });
    fs.writeFileSync(reqPath, JSON.stringify({
      kind: 'extensions', args: rawArgs, cwd: process.cwd(),
      env: Object.fromEntries(['HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy', 'NODE_EXTRA_CA_CERTS', 'SSL_CERT_FILE', 'SSL_CERT_DIR']
        .filter((k) => process.env[k] !== undefined).map((k) => [k, process.env[k]])),
    }), 'utf8');
  } catch (error) {
    console.error(`codium: cannot write request file: ${error.message}`);
    return 1;
  }
  const sent = dispatchUrl(`vscodium://ohos-cli/${id}`);
  if (!sent.ok) {
    try { fs.unlinkSync(reqPath); } catch {}
    console.error(`codium: ${sent.error}`);
    return 1;
  }

  const deadline = Date.now() + 135000;
  while (Date.now() < deadline) {
    if (fs.existsSync(resPath)) {
      try {
        const reply = JSON.parse(fs.readFileSync(resPath, 'utf8'));
        fs.unlinkSync(resPath);
        const code = Number(reply.code) || 0;
        if (reply.stdout) { process.stdout.write(reply.stdout); }
        if (reply.stderr) {
          let errText = reply.stderr;
          if (code === 0 && errText.startsWith('Error: Error loading shared library') && errText.includes('spdlog')) {
            const blockEnd = errText.indexOf('\n}');
            if (blockEnd !== -1) {
              errText = errText.slice(blockEnd + 2).trim();
            } else {
              errText = '';
            }
            if (errText) { errText += '\n'; }
          }
          if (errText) { process.stderr.write(errText); }
        }
        return code;
      } catch (error) {
        console.error(`codium: invalid response: ${error.message}`);
        return 1;
      }
    }
    await sleep(200);
  }
  try { fs.unlinkSync(reqPath); } catch {}
  console.error('codium: timed out waiting for the editor to run the extension command.');
  return 1;
}

async function runStatusCommand() {
  const id = crypto.randomUUID();
  const reqPath = path.join(SPOOL_DIR, `${id}.json`);
  const resPath = path.join(SPOOL_DIR, `${id}.result.json`);
  try {
    fs.mkdirSync(SPOOL_DIR, { recursive: true });
    fs.writeFileSync(reqPath, JSON.stringify({ kind: 'status', args: [], cwd: process.cwd() }), 'utf8');
  } catch (error) {
    console.error(`codium: cannot write status request: ${error.message}`);
    return 1;
  }
  const sent = dispatchUrl(`vscodium://ohos-cli/${id}`);
  if (!sent.ok) {
    try { fs.unlinkSync(reqPath); } catch {}
    console.error(`codium: ${sent.error}`);
    return 1;
  }
  const deadline = Date.now() + 60000;
  while (Date.now() < deadline) {
    if (fs.existsSync(resPath)) {
      try {
        const reply = JSON.parse(fs.readFileSync(resPath, 'utf8'));
        fs.unlinkSync(resPath);
        if (reply.stdout) {
          const text = reply.stdout.trim();
          try {
            console.log(JSON.stringify(JSON.parse(text), null, 2));
          } catch {
            process.stdout.write(reply.stdout);
          }
        }
        if (reply.stderr) { process.stderr.write(reply.stderr); }
        return Number(reply.code) || 0;
      } catch (error) {
        console.error(`codium: invalid status response: ${error.message}`);
        return 1;
      }
    }
    await sleep(200);
  }
  try { fs.unlinkSync(reqPath); } catch {}
  console.error('codium: timed out waiting for --status from the editor.');
  return 1;
}

async function waitForMarker(marker) {
  while (fs.existsSync(marker)) {
    await sleep(300);
  }
}

async function main() {
  ensureSpoolDir();
  const rawArgs = process.argv.slice(2);

  if (rawArgs.includes('--version') || rawArgs.includes('-v')) {
    console.log(`${VERSION}\n${COMMIT}\n${arch()}`);
    return 0;
  }
  if (rawArgs.includes('--help') || rawArgs.includes('-h')) {
    printHelp();
    return 0;
  }

  if (rawArgs.includes('--status')) {
    return await runStatusCommand();
  }
  if (rawArgs[0] === 'tunnel' || rawArgs.includes('--tunnel')) {
    console.error('codium: the tunnel server command is not supported on OpenHarmony (no openharmony-arm64 server package is published). Use an SSH remote extension or connect to a remote host from the integrated terminal instead.');
    return 2;
  }
  if (isExtensionCommand(rawArgs)) {
    return await runExtensionCommand(rawArgs);
  }

  const cwd = process.cwd();
  const prepared = prepareOpenArgs(rawArgs, cwd);
  const id = crypto.randomUUID();
  const reqPath = path.join(SPOOL_DIR, `${id}.json`);
  try {
    fs.writeFileSync(reqPath, JSON.stringify({ kind: 'open', args: prepared.args, cwd, cleanup: prepared.cleanups }), 'utf8');
  } catch (error) {
    console.error(`codium: cannot write request file: ${error.message}`);
    return 1;
  }

  const sent = dispatchUrl(`vscodium://ohos-cli/${id}`);
  if (!sent.ok) {
    try { fs.unlinkSync(reqPath); } catch {}
    if (prepared.waitMarker) { try { fs.unlinkSync(prepared.waitMarker); } catch {} }
    console.error(`codium: ${sent.error}`);
    return 1;
  }

  if (prepared.waitMarker) {
    const cleanup = () => {
      try { fs.unlinkSync(prepared.waitMarker); } catch {}
      process.exit(130);
    };
    process.on('SIGINT', cleanup);
    process.on('SIGTERM', cleanup);
    await waitForMarker(prepared.waitMarker);
  }
  return 0;
}

main().then((code) => process.exit(code), (error) => {
  console.error(`codium: ${error && error.stack ? error.stack : error}`);
  process.exit(1);
});
