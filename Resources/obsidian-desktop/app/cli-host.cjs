'use strict';

const fs = require('node:fs');
const path = require('node:path');

const CLI_MARKER = 'hybrora-obsidian-cli';
const CLI_SUBDIR = path.join('.local', 'bin');

function renderClientScript() {
  return `#!/bin/sh
':' //; PATH="$HOME/.harmonybrew/opt/node/bin:$HOME/.harmonybrew/bin:$PATH" exec node "$0" "$@"
// ${CLI_MARKER}
'use strict';

const net = require('node:net');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const configPath = path.join(os.homedir(), '.cache', 'obsidian-desktop', 'cli.json');

let config;
try {
  config = JSON.parse(fs.readFileSync(configPath, 'utf8'));
} catch {
  console.error('The CLI is unable to find Obsidian. Please make sure Obsidian is running and try again.');
  process.exit(1);
}
if (typeof config.port !== 'number' || typeof config.token !== 'string') {
  console.error('The CLI is unable to find Obsidian. Please make sure Obsidian is running and try again.');
  process.exit(1);
}

const socket = net.connect({ port: config.port, host: '127.0.0.1' }, () => {
  socket.write(config.token + '\\n');
  const argv = process.argv.slice(2);
  const header = JSON.stringify({ argv, tty: Boolean(process.stdin.isTTY), cwd: process.cwd() });
  socket.write(header + '\\n');
  if (process.stdin.isTTY) {
    if (typeof process.stdin.setRawMode === 'function') {
      try { process.stdin.setRawMode(true); } catch {}
    }
    process.stdin.pipe(socket);
  }
});
socket.pipe(process.stdout);

socket.on('error', () => {
  console.error('The CLI is unable to find Obsidian. Please make sure Obsidian is running and try again.');
  process.exit(1);
});
process.stdin.on('error', () => {});
process.on('SIGINT', () => process.exit(0));
`;
}

function createCliRegistration({ homeDir }) {
  const binDir = path.join(homeDir, CLI_SUBDIR);
  const targetPath = path.join(binDir, 'obsidian');
  const expected = renderClientScript();

  function install() {
    fs.mkdirSync(binDir, { recursive: true });
    const tmpPath = path.join(binDir, `.obsidian-${process.pid}.tmp`);
    try {
      fs.writeFileSync(tmpPath, expected, { mode: 0o755 });
      fs.chmodSync(tmpPath, 0o755);
      fs.renameSync(tmpPath, targetPath);
    } finally {
      try { fs.unlinkSync(tmpPath); } catch {}
    }
    return targetPath;
  }

  function uninstall() {
    let content;
    try {
      content = fs.readFileSync(targetPath, 'utf8');
    } catch (error) {
      if (error && error.code === 'ENOENT') return false;
      throw error;
    }
    if (!content.includes(CLI_MARKER)) return false;
    fs.unlinkSync(targetPath);
    return true;
  }

  return { binDir, targetPath, install, uninstall };
}

function installCliHost({ electron, app, homeDir, userDataDir, log }) {
  const note = log || (() => {});
  const registration = createCliRegistration({ homeDir });

  const handleRegister = async () => {
    try {
      const target = registration.install();
      return {
        success: true,
        message: `Successfully registered to ${registration.binDir}.`,
      };
    } catch (error) {
      return { success: false, message: String((error && error.message) || error) };
    }
  };

  const syncCommand = (enabled) => {
    try {
      if (enabled) {
        registration.install();
      } else {
        registration.uninstall();
      }
    } catch (error) {
      note('cli command sync failed: ' + String((error && error.message) || error));
    }
  };

  const ipcMain = electron.ipcMain;
  const originalHandle = ipcMain.handle.bind(ipcMain);
  ipcMain.handle = (channel, listener) => {
    if (channel === 'register-cli') return originalHandle(channel, handleRegister);
    return originalHandle(channel, listener);
  };

  const originalOn = ipcMain.on.bind(ipcMain);
  ipcMain.on = (channel, listener) => {
    if (channel !== 'cli') return originalOn(channel, listener);
    const wrapped = (event, value) => {
      listener(event, value);
      syncCommand(event.returnValue === true);
    };
    return originalOn(channel, wrapped);
  };

  const syncOnStartup = () => {
    let config = {};
    try {
      config = JSON.parse(fs.readFileSync(path.join(userDataDir, 'obsidian.json'), 'utf8'));
    } catch {}
    syncCommand(config && config.cli === true);
  };

  app.whenReady().then(syncOnStartup, () => {});
  return { ...registration, handleRegister, syncCommand, syncOnStartup };
}

module.exports = { CLI_MARKER, renderClientScript, createCliRegistration, installCliHost };
