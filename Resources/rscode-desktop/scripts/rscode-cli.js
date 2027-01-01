'use strict';

// OpenHarmony launcher for RSCode's command line.  The HAP has no separate executable for cli.rs; this
// script talks to the running application over its launch socket and cold-starts it through `aa start`.
// Extension-management commands run in the app process through the same socket.

const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

let product = {};
try {
  product = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'product.json'), 'utf8'));
} catch {
  product = {};
}

const program = product.applicationName || 'rscode';
const version = product.version || '1.151.0';
const commit = product.commit || 'Unknown commit';

function displayVersion() {
  const release = Number(product.release || 0);
  if (!release) {
    return version;
  }
  const dash = version.indexOf('-');
  return dash >= 0
    ? `${version.slice(0, dash)}.${release}${version.slice(dash)}`
    : `${version}.${release}`;
}

function arch() {
  return process.arch === 'arm64' || process.arch === 'aarch64' ? 'arm64' : process.arch;
}

function userDataDir() {
  if (process.env.RSCODE_USER_DATA) {
    return process.env.RSCODE_USER_DATA;
  }
  try {
    for (const user of fs.readdirSync('/data/app/el2')) {
      const candidate = `/data/app/el2/${user}/base/com.social4hyq.rscode/haps/entry/files/home/.rscode`;
      if (fs.existsSync(candidate)) {
        return candidate;
      }
    }
  } catch {
    // fall through
  }
  if (process.env.HOME) {
    const candidate = path.join(process.env.HOME, '.rscode');
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  return '/storage/Users/currentUser/.rscode';
}

function uniqueName(prefix) {
  return `${prefix}-${Date.now()}-${Math.random().toString(16).slice(2)}`;
}

function ensureCliDir() {
  const dir = path.join(userDataDir(), 'cli');
  fs.mkdirSync(dir, { recursive: true });
  return dir;
}

function aaPath() {
  for (const candidate of ['/bin/aa', '/system/bin/aa', '/usr/bin/aa']) {
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  return 'aa';
}

function launchApp(extraArgs) {
  const result = spawnSync(aaPath(), ['start', '-a', 'EntryAbility', '-b', 'com.social4hyq.rscode', ...extraArgs], {
    encoding: 'utf8',
    timeout: 30000,
  });
  if (result.error) {
    return { ok: false, error: String(result.error) };
  }
  if (result.status !== 0) {
    return { ok: false, error: (result.stderr || result.stdout || `aa exited ${result.status}`).trim() };
  }
  return { ok: true };
}

function requestSocket(socketPath, payload, timeoutMs) {
  return new Promise((resolve) => {
    let finished = false;
    let connected = false;
    let data = '';
    const socket = net.createConnection(socketPath);
    const finish = (result) => {
      if (finished) {
        return;
      }
      finished = true;
      try {
        socket.destroy();
      } catch {
        // ignore
      }
      resolve(result);
    };
    socket.setEncoding('utf8');
    if (timeoutMs > 0) {
      socket.setTimeout(timeoutMs);
    }
    socket.once('connect', () => {
      connected = true;
      try {
        socket.write(`${JSON.stringify(payload)}\n`);
      } catch {
        finish({ connected: true, ok: false, line: '' });
      }
    });
    socket.on('data', (chunk) => {
      data += chunk;
      const newline = data.indexOf('\n');
      if (newline >= 0) {
        finish({ connected: true, ok: true, line: data.slice(0, newline) });
      }
    });
    socket.once('timeout', () => finish({ connected, ok: false, line: '' }));
    socket.once('error', () => finish({ connected, ok: false, line: '' }));
    socket.once('close', () => finish({ connected, ok: false, line: '' }));
  });
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitForMarker(marker) {
  while (fs.existsSync(marker)) {
    await sleep(300);
  }
}

function printHelp() {
  console.log(`${product.nameLong || 'RSCode'} ${displayVersion()}

Usage: ${program} [options] [path ...]

Options:
  -h, --help                         Print usage.
  -v, --version                      Print version.
  -n, --new-window                   Force to open a new window.
  -r, --reuse-window                 Force to open a file or folder in an already opened window.
  -w, --wait                         Wait for the files to be closed before returning.
  -g, --goto <file:line[:column]>    Open a file at the specified line and column.
  -a, --add <folder>                 Add folder(s) to the last active window.
  -d, --diff <file> <file>           Compare two files with each other.
  -m, --merge <path1> <path2> <base> <result>
                                     Perform a three-way merge.
  --folder-uri <uri>                 Open a folder by URI.
  --file-uri <uri>                   Open a file by URI.
  --open-url <url>                   Open a URL.
  -                                  Read from stdin.
  --list-extensions [--show-versions] [--category <category>]
  --install-extension <id|vsix> [...]
  --uninstall-extension <id> [...]
  --update-extensions
  --locate-extension <id> [...]

Extension management commands run in the running application; file and folder arguments open in it.`);
}

function extensionCommand(args) {
  const extensionFlags = new Set([
    '--install-extension',
    '--uninstall-extension',
    '--list-extensions',
    '--update-extensions',
    '--locate-extension',
    '--install-source',
    '--show-versions',
    '--category',
  ]);
  return args.some((arg) => {
    const name = arg.includes('=') ? arg.slice(0, arg.indexOf('=')) : arg;
    return extensionFlags.has(name);
  });
}

function prepareArgs(rawArgs) {
  const args = [...rawArgs];
  let stdinTemp = null;
  if (args.includes('-') && !process.stdin.isTTY) {
    try {
      const input = fs.readFileSync(0);
      stdinTemp = path.join(ensureCliDir(), uniqueName('stdin'));
      fs.writeFileSync(stdinTemp, input);
      const index = args.indexOf('-');
      args.splice(index, 1, stdinTemp);
      args.push('--skip-add-to-recently-opened');
    } catch (error) {
      console.error(`Failed to read from stdin: ${error}`);
    }
  }
  for (let index = args.length - 1; index >= 0; index--) {
    if (args[index] === '-') {
      args.splice(index, 1);
    }
  }
  let marker = null;
  if (args.some((arg) => arg === '--wait' || arg === '-w')) {
    marker = path.join(ensureCliDir(), uniqueName('wait'));
    fs.writeFileSync(marker, '');
    args.push('--waitMarkerFilePath', marker);
  }
  if (marker) {
    process.on('SIGINT', () => {
      try {
        fs.unlinkSync(marker);
      } catch {
        // ignore
      }
      process.exit(130);
    });
  }
  return { args, marker, stdinTemp };
}

async function main() {
  const rawArgs = process.argv.slice(2);
  if (rawArgs.some((arg) => arg === '--version' || arg === '-v')) {
    console.log(`${displayVersion()}\n${commit}\n${arch()}`);
    return 0;
  }
  if (rawArgs.some((arg) => arg === '--help' || arg === '-h')) {
    printHelp();
    return 0;
  }

  const userData = userDataDir();
  // native/crates/app/src/launch.rs unix_socket_name(): ${version[0..4]}-[quality-]main.sock
  const shortVersion = version.slice(0, 4);
  const dash = version.indexOf('-');
  const socketVersion = dash >= 0 ? `${shortVersion}${version.slice(dash)}` : shortVersion;
  const socketPath = path.join(userData, `${socketVersion}-main.sock`);
  const cwd = process.cwd();

  if (rawArgs.some((arg) => arg === '--status' || arg === '-s')) {
    const response = await requestSocket(socketPath, { status: true }, 3000);
    if (response.ok && response.line) {
      console.log(response.line);
      return 0;
    }
    console.error('rscode: the application is not running.');
    return 1;
  }

  if (extensionCommand(rawArgs)) {
    const payload = { cli: true, args: [program, ...rawArgs], cwd };
    let response = await requestSocket(socketPath, payload, 0);
    if (!response.ok) {
      const launched = launchApp([]);
      if (!launched.ok) {
        console.error(`rscode: ${launched.error}`);
        return 1;
      }
      const deadline = Date.now() + 30000;
      while (!response.ok && Date.now() < deadline) {
        await sleep(300);
        response = await requestSocket(socketPath, payload, 0);
      }
    }
    if (!response.ok) {
      console.error('rscode: could not reach the running application.');
      return 1;
    }
    let reply;
    try {
      reply = JSON.parse(response.line);
    } catch {
      console.error('rscode: invalid reply from the application.');
      return 1;
    }
    if (reply.stdout) {
      process.stdout.write(reply.stdout);
    }
    if (reply.stderr) {
      process.stderr.write(reply.stderr);
    }
    return Number(reply.code) || 0;
  }

  const prepared = prepareArgs(rawArgs);
  const payload = { args: [program, ...prepared.args], cwd, launchedFromCli: true };
  let response = await requestSocket(socketPath, payload, 2000);
  if (response.ok && response.line.trim() === 'ok') {
    if (prepared.marker) {
      await waitForMarker(prepared.marker);
      if (prepared.stdinTemp) {
        try {
          fs.unlinkSync(prepared.stdinTemp);
        } catch {
          // ignore
        }
      }
    }
    return 0;
  }

  // No running instance: pass the command line through the initial Want so the first window opens
  // with the requested files or folder instead of restoring an unrelated window first.
  let launched;
  if (prepared.args.length === 0) {
    launched = launchApp([]);
  } else {
    launched = launchApp(['--ps', 'rscodeCli', JSON.stringify({ args: prepared.args, cwd })]);
  }
  if (!launched.ok) {
    if (prepared.marker) {
      try {
        fs.unlinkSync(prepared.marker);
      } catch {
        // ignore
      }
    }
    console.error(`rscode: ${launched.error}`);
    return 1;
  }
  if (prepared.marker) {
    await waitForMarker(prepared.marker);
    if (prepared.stdinTemp) {
      try {
        fs.unlinkSync(prepared.stdinTemp);
      } catch {
        // ignore
      }
    }
  }
  return 0;
}

main().then((code) => process.exit(code), (error) => {
  console.error(`rscode: ${error && error.stack ? error.stack : error}`);
  process.exit(1);
});
