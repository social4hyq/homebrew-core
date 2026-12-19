'use strict';

// Ownership tracking for app-server processes started by this shell. The
// desktop runs its own isolated server; no terminal IPC endpoint is published.
const path = require('node:path');

function isDesktopAppServerArgs(args) {
  if (!Array.isArray(args) || args.some((value) => typeof value !== 'string')) return false;
  let seen = false;
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (arg === '-c' || arg === '--config' || arg === '--enable' || arg === '--disable') {
      if (index + 1 >= args.length) return false;
      index += 1;
    } else if (arg === 'app-server' && !seen) {
      seen = true;
    } else if (arg === '--analytics-default-enabled' && seen) {
      // the only flag the desktop adds after the subcommand
    } else {
      return false;
    }
  }
  return seen;
}

function processAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === 'EPERM';
  }
}

const ownershipPrefix = 'owned-app-server-';

// The vendor can spawn the server from a utility process. Record ownership in
// the app's private directory, scoped to this run to ignore old registrations.
function markOwnedAppServer(directory, run, child, fs) {
  if (!run || !child.pid) return () => {};
  const marker = path.join(directory, `${ownershipPrefix}${run}-${child.pid}`);
  const remove = () => { try { fs.unlinkSync(marker); } catch {} };
  try { fs.writeFileSync(marker, '', { mode: 0o600 }); } catch {}
  child.once('error', remove);
  child.once('exit', remove);
  return remove;
}

function hasOwnedAppServer(directory, run, fs, isAlive = processAlive) {
  const prefix = `${ownershipPrefix}${run}-`;
  return fs.readdirSync(directory).some(name => {
    if (!name.startsWith(prefix)) return false;
    const pid = Number(name.slice(prefix.length));
    return Number.isSafeInteger(pid) && pid > 0 && isAlive(pid);
  });
}

module.exports = { hasOwnedAppServer, isDesktopAppServerArgs, markOwnedAppServer };
