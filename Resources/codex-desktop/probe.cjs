const { spawn } = require('node:child_process');
const { mkdir } = require('node:fs/promises');
const { createInterface } = require('node:readline');

async function probeCodex(executable, state, hostPath = process.env.PATH) {
  await mkdir(state, { recursive: true, mode: 0o700 });
  return new Promise((resolve, reject) => {
    const child = spawn(executable, ['app-server', '--listen', 'stdio://'], {
      cwd: state,
      env: { ...process.env, HOME: state, CODEX_HOME: state, XDG_CONFIG_HOME: state,
        XDG_DATA_HOME: state, XDG_CACHE_HOME: state, XDG_STATE_HOME: state, TMPDIR: state, PATH: hostPath },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    child.stderr.resume();
    const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
    let finished = false;
    const timer = setTimeout(() => finish(new Error('等待 Codex app-server 握手超时。')), 12000);
    function finish(error, result) {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      lines.close();
      child.stdin.end();
      child.kill();
      if (error) reject(error);
      else resolve(result);
    }
    child.once('error', error => finish(new Error(`无法启动宿主 Codex（${error.code || error.message}）。`)));
    child.once('exit', code => finish(new Error(`Codex 握手前退出（${code ?? 'signal'}）。`)));
    child.stdin.on('error', error => finish(error));
    lines.on('line', line => {
      let message;
      try { message = JSON.parse(line); } catch { return; }
      if (message.id !== 1) return;
      if (!message.result) return finish(new Error('Codex 未接受初始化请求。'));
      finish(null, message.result.userAgent || 'Codex app-server');
    });
    child.stdin.write(JSON.stringify({ id: 1, method: 'initialize', params: {
      clientInfo: { name: 'codex_import_lab', title: 'Codex Import Lab', version: require('./package.json').version }, capabilities: null,
    } }) + '\n');
  });
}

module.exports = { probeCodex };
