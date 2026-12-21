import { createHash } from 'node:crypto';
import { readlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

export default {
  id: 'herdr.core.resume',
  setup(api) { return watch(() => api.ui.router.current().sessionID); },
  tui(api) { return watch(() => api.route.current?.params?.sessionID); },
};

function watch(selectedSession) {
  const token = process.env.OSC7577_TOKEN;
  if (!token) return;
  const executable = join(homedir(), '.harmonybrew/bin/opencode');
  let reported;
  function report() {
    const session = selectedSession();
    if (!session || session === reported || !/^ses_[A-Za-z0-9]+$/.test(session)) return;
    const argv = [executable, '--standalone', '--session', session].map(value => Buffer.from(value).toString('base64')).join(',');
    const body = `pid=${process.pid}:time=${Math.floor(Date.now() / 1000)}:argv=${argv}`;
    const mac = createHash('sha256').update(`${body}:${token}`).digest('hex');
    try {
      const tty = readlinkSync('/proc/self/fd/1');
      if (!/^\/dev\/pts\/\d+$/.test(tty)) return;
      writeFileSync(tty, `\x1b]7577;${body}:mac=${mac}\x07`, { flag: 'w' });
      reported = session;
    } catch {}
  }
  const timer = setInterval(report, 500);
  return () => clearInterval(timer);
}
