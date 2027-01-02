'use strict';

// A stand-in for the orca CLI/runtime, for the shell and script tests.
//   fake-orca.cjs serve --port N --json     serves /web-index.html on N, prints the ready record,
//                                           writes orca-runtime.json into ORCA_USER_DATA
//   fake-orca.cjs terminal list --json      prints how many terminals there are (FAKE_TERMINALS)
//   fake-orca.cjs agent list --json         prints agent states (FAKE_AGENTS JSON, else FAKE_TERMINALS working)
//   fake-orca.cjs status                    prints which profile it was pointed at
// FAKE_INSTALLATION decides the host the link is for; FAKE_ORCA_LOG gets one JSON line per start.
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');

const args = process.argv.slice(2);
if (process.env.FAKE_ORCA_LOG) fs.appendFileSync(process.env.FAKE_ORCA_LOG, JSON.stringify({ args, profile: process.env.ORCA_USER_DATA_PATH || null, path: process.env.PATH || '', ldLibraryPath: process.env.LD_LIBRARY_PATH || '', home: process.env.HOME || '', cwd: process.cwd(), tmpdir: process.env.TMPDIR || '', orcaUserData: process.env.ORCA_USER_DATA || '', nodeOptions: process.env.NODE_OPTIONS || '', bundleLibDir: process.env.ORCA_BUNDLE_LIB_DIR || '' }) + '\n');

function pairingLink(port, installation) {
  const payload = { v: 2, endpoint: `ws://127.0.0.1:${port}`, deviceToken: 'tok', publicKeyB64: 'key-' + installation,
    scope: 'runtime', hostDescriptor: { installationId: installation } };
  const code = Buffer.from(JSON.stringify(payload)).toString('base64url');
  return `http://127.0.0.1:${port}/web-index.html#pairing=${encodeURIComponent('orca://pair?code=' + code)}`;
}

if (args[0] === 'serve' || path.basename(process.argv[1]) === 'orcad-server.js') {
  let port = Number(args[args.indexOf('--port') + 1]);
  const runtimeId = process.env.FAKE_RUNTIME_ID || 'runtime-own-1';
  const installation = process.env.FAKE_INSTALLATION || 'own-host';
  const server = http.createServer((request, response) => {
    response.statusCode = request.url.startsWith('/web-index.html') ? 200 : 404;
    response.end(response.statusCode === 200 ? '<html></html>' : '');
  });
  server.listen(port, '127.0.0.1', () => {
    port = server.address().port;
    const root = process.env.ORCA_USER_DATA;
    if (root && !process.env.FAKE_NO_RUNTIME_JSON) {
      fs.mkdirSync(root, { recursive: true });
      fs.writeFileSync(path.join(root, 'orca-runtime.json'), JSON.stringify({
        runtimeId: process.env.FAKE_RUNTIME_JSON_ID || runtimeId, pid: process.pid, transports: [{ kind: 'ws', port }], authToken: 'secret-token', startedAt: 1,
      }));
    }
    process.stdout.write(JSON.stringify({
      type: 'orca_server_ready', schemaVersion: 1, runtimeId, endpoint: `ws://127.0.0.1:${port}`,
      pairing: { available: true, webClientUrl: pairingLink(port, installation) },
    }) + '\n');
  });
  process.on('SIGTERM', () => process.exit(0));
} else if (args[0] === 'agent' && args[1] === 'list') {
  if (process.env.FAKE_AGENTS === 'fail' || process.env.FAKE_TERMINALS === 'fail') process.exit(1);
  let agents;
  if (process.env.FAKE_AGENTS !== undefined) {
    agents = JSON.parse(process.env.FAKE_AGENTS);
  } else {
    agents = Array.from({ length: Number(process.env.FAKE_TERMINALS || 0) }, () => ({ state: 'working' }));
  }
  process.stdout.write(JSON.stringify({ ok: true, result: { agents, truncated: false } }) + '\n');
} else if (args[0] === 'terminal' && args[1] === 'list') {
  if (process.env.FAKE_TERMINALS === 'fail') process.exit(1);
  process.stdout.write(JSON.stringify({ ok: true, result: { terminals: [], totalCount: Number(process.env.FAKE_TERMINALS || 0) } }) + '\n');
} else {
  process.stdout.write('fake-orca ' + args.join(' ') + ' profile=' + (process.env.ORCA_USER_DATA_PATH || '') + '\n');
}
module.exports = { pairingLink };
