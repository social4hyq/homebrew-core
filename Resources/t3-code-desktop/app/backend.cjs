'use strict';

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}

const { spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { parsePairingUrl } = require('./pairing.cjs');

const ANSI_RE = /\u001b\[[0-?]*[ -/]*[@-~]/g;
const PAIRING_LINE_RE = /^\s*Pairing URL:\s*\S+\s*$/im;
const MAX_OUTPUT = 1024 * 1024;
const PROBE_PATH = '/.well-known/t3/environment';
const PROBE_TIMEOUT_MS = 2500;

function codedError(message, code) {
  return Object.assign(new Error(message), { code });
}

function systemCode(error) {
  return typeof error?.code === 'string' && /^[A-Z0-9_]{1,32}$/.test(error.code)
    ? error.code
    : 'UNKNOWN';
}

function pairingUrlFromOutput(output) {
  const text = String(output || '').replace(ANSI_RE, '');
  for (const line of text.split(/\r?\n/)) {
    const match = /^\s*Pairing URL:\s*(\S+)\s*$/.exec(line);
    if (!match) continue;
    return parsePairingUrl(match[1]);
  }
  return null;
}

// The HAP sandbox cannot always see the host server's PID, so `t3 pair` may
// report "no server" even when one is live. Read the persisted runtime state
// and probe its HTTP endpoint instead; that works across the process boundary.
function readServerState(t3codeHome, readFile) {
  const statePath = path.join(t3codeHome, 'userdata', 'server-runtime.json');
  try {
    const state = JSON.parse(readFile(statePath, 'utf8'));
    if (!state || typeof state.origin !== 'string') return null;
    const match = /^http:\/\/(127\.0\.0\.1|localhost|\[::1\]):(\d+)$/i.exec(state.origin);
    if (!match) return null;
    const port = Number(match[2]);
    if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
    return state;
  } catch {
    return null;
  }
}

function probeServer(origin, timeoutMs, httpGet) {
  return new Promise((resolve) => {
    let settled = false;
    const finish = (ok) => {
      if (settled) return;
      settled = true;
      resolve(ok);
    };
    try {
      const url = new URL(PROBE_PATH, origin);
      const request = httpGet(url, { timeout: timeoutMs }, (response) => {
        let body = '';
        response.setEncoding('utf8');
        response.on('data', (chunk) => {
          if (body.length < 64 * 1024) body += chunk;
        });
        response.on('end', () => {
          // Only treat a 200 as a live T3 server when the endpoint carries T3
          // identity fields; a random loopback service must not receive an
          // auto-minted pairing token.
          let isT3 = false;
          try {
            const parsed = JSON.parse(body);
            isT3 = typeof parsed.serverVersion === 'string'
              && typeof parsed.orchestrationProtocolVersion === 'number';
          } catch {}
          finish(response.statusCode === 200 && isT3);
        });
      });
      request.once('error', () => finish(false));
      request.once('timeout', () => {
        request.destroy();
        finish(false);
      });
    } catch {
      finish(false);
    }
  });
}

function runCommand(cliPath, args, options, spawnProcess) {
  return new Promise((resolve, reject) => {
    let stdout = '';
    let stderr = '';
    const stdoutChunks = [];
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      stdout = '';
      stderr = '';
      if (child.exitCode === null && !child.killed) child.kill();
      reject(codedError('T3 CLI command timed out', 'CLI_TIMEOUT'));
    }, options.timeoutMs || 30_000);
    const child = spawnProcess(cliPath, args, {
      cwd: options.home,
      env: options.env,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    child.stdout.on('data', (chunk) => {
      stdoutChunks.push(Buffer.from(chunk));
      const size = stdoutChunks.reduce((sum, item) => sum + item.length, 0);
      if (size <= MAX_OUTPUT) stdout = Buffer.concat(stdoutChunks).toString('utf8');
      else stdoutChunks.length = 0;
    });
    child.stderr.resume();
    child.stderr.on('data', (chunk) => {
      if (stderr.length < MAX_OUTPUT) stderr += chunk.toString('utf8').slice(0, MAX_OUTPUT - stderr.length);
    });
    child.once('error', (error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      stdout = '';
      stderr = '';
      reject(codedError('Could not execute the T3 CLI', `CLI_SPAWN_${systemCode(error)}`));
    });
    child.once('close', (code) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve({ code, output: stdout });
      stdout = '';
      stderr = '';
    });
  });
}

function waitForServePairingUrl(child, timeoutMs) {
  return new Promise((resolve, reject) => {
    let output = '';
    let settled = false;
    const timer = setTimeout(() => finish(codedError('T3 server startup timed out', 'SERVE_TIMEOUT')), timeoutMs);
    const finish = (error, url) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      output = '';
      if (error) reject(error);
      else resolve(url);
    };
    const onData = (chunk) => {
      if (settled) return;
      output += chunk.toString('utf8');
      if (output.length > MAX_OUTPUT) output = output.slice(-MAX_OUTPUT);
      const lastLine = output.lastIndexOf('\n');
      const complete = lastLine < 0 ? '' : output.slice(0, lastLine + 1);
      const url = pairingUrlFromOutput(complete);
      if (url) finish(null, url);
      else if (PAIRING_LINE_RE.test(complete)) {
        finish(codedError('T3 emitted an invalid Pairing URL', 'PAIR_URL_INVALID'));
      }
    };
    child.stdout.on('data', onData);
    child.stderr.on('data', onData);
    child.once('error', (error) => {
      finish(codedError('Could not start the T3 server', `SERVE_SPAWN_${systemCode(error)}`));
    });
    child.once('close', (code) => {
      const exitCode = Number.isInteger(code) && code >= 0 && code <= 255 ? code : 'UNKNOWN';
      finish(codedError('The T3 server exited before becoming ready', `SERVE_EXIT_${exitCode}`));
    });
  });
}

function createBackendController(config, dependencies = {}) {
  const spawnProcess = dependencies.spawn || spawn;
  const readFile = dependencies.readFile || fs.readFileSync;
  const httpGet = dependencies.httpGet || http.get;
  const timeoutMs = dependencies.timeoutMs || 60_000;
  let ownedServer = null;
  let stopped = false;

  async function connect() {
    if (stopped) throw codedError('T3 desktop is shutting down', 'T3_STOPPING');
    if (!config || typeof config.cliPath !== 'string' || !config.cliPath.startsWith('/')) {
      throw codedError('Automatic T3 startup is not configured', 'CLI_NOT_CONFIGURED');
    }
    if (typeof config.home !== 'string' || !config.home.startsWith('/')) {
      throw codedError('The host home directory is not configured', 'HOME_NOT_CONFIGURED');
    }
    // A packaged runtime is a bare node binary plus the CLI script path that
    // has to be prepended to every invocation; a host installation sets no
    // prefix and spawns its launcher directly.
    const cliArgs = config.cliArgs === undefined ? [] : config.cliArgs;
    if (!Array.isArray(cliArgs) || !cliArgs.every((arg) => typeof arg === 'string')) {
      throw codedError('The CLI arguments are not configured', 'CLI_ARGS_NOT_CONFIGURED');
    }

    const t3codeHome = config.env && config.env.T3CODE_HOME
      ? config.env.T3CODE_HOME
      : path.join(config.home, '.t3');
    if (typeof t3codeHome !== 'string' || !path.isAbsolute(t3codeHome)) {
      throw codedError('The host T3 data directory is not configured', 'T3_HOME_NOT_CONFIGURED');
    }
    const env = {
      ...hostSpawnEnv(process.env, { bundleLibraryDirs: [path.dirname(process.execPath)] }),
      ...config.env,
      HOME: config.home,
      PATH: config.env && config.env.PATH ? config.env.PATH : process.env.PATH,
      T3CODE_HOME: t3codeHome,
    };
    for (const key of ['XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME']) {
      if (!config.env || !Object.hasOwn(config.env, key)) delete env[key];
    }

    // Reuse a live server by probing its HTTP endpoint. The persisted state
    // carries the origin; no PID-visibility check is needed inside the HAP.
    const state = readServerState(t3codeHome, readFile);
    if (state && await probeServer(state.origin, PROBE_TIMEOUT_MS, httpGet)) {
      const result = await runCommand(config.cliPath, [
        ...cliArgs,
        'auth', 'pairing', 'create', '--base-dir', t3codeHome,
        '--base-url', state.origin, '--ttl', '5m',
        '--label', 'T3-Code-Desktop', '--json',
      ], { home: config.home, env, timeoutMs: 30_000 }, spawnProcess);
      if (result.code === 0) {
        try {
          const parsed = JSON.parse(result.output);
          const url = parsePairingUrl(parsed.pairUrl);
          if (url) return { pairingUrl: url, startedByApp: false };
          throw codedError('t3 auth pairing create returned an invalid URL', 'PAIR_URL_INVALID');
        } catch (error) {
          if (error.code === 'PAIR_URL_INVALID') throw error;
          throw codedError('t3 auth pairing create returned invalid JSON', 'PAIR_JSON_INVALID');
        }
      }
      const exitCode = Number.isInteger(result.code) && result.code >= 0 && result.code <= 255
        ? result.code : 'UNKNOWN';
      throw codedError('Could not mint a pairing URL from the live server', `MINT_EXIT_${exitCode}`);
    }

    // No live server: start our own. Only this child is owned by the app.
    const child = spawnProcess(config.cliPath, [
      ...cliArgs,
      'serve', '--mode', 'desktop', '--base-dir', t3codeHome,
      '--host', '127.0.0.1', '--no-browser',
    ], {
      cwd: config.home,
      env,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    ownedServer = child;
    try {
      const pairingUrl = await waitForServePairingUrl(child, timeoutMs);
      return { pairingUrl, startedByApp: true };
    } catch (error) {
      if (ownedServer === child) ownedServer = null;
      if (child.exitCode === null && !child.killed) child.kill();
      throw error;
    }
  }

  function stopOwnedServer() {
    stopped = true;
    const child = ownedServer;
    ownedServer = null;
    if (child && child.exitCode === null && !child.killed) child.kill();
  }

  function ownsRunningServer() {
    return Boolean(ownedServer?.pid && ownedServer.exitCode === null && ownedServer.signalCode === null && !ownedServer.killed);
  }

  return { connect, ownsRunningServer, stopOwnedServer };
}

const backend = { pairingUrlFromOutput, readServerState, probeServer, createBackendController };
if (typeof module === 'object' && module.exports) module.exports = backend;
