// Runs `magpie web`, records its loopback link in ~/.config/magpie-app/{web.json,web-key},
// and reuses a live registered page when started without options (only --no-open).
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { probe, readTarget, register, saveKey, unregister } from "../_shared/magpie-web/shared-web.cjs";

const args = process.argv.slice(2), real = process.env.MAGPIE_REAL, home = process.env.HOME || "";
if (!real) { console.error("magpie: MAGPIE_REAL is not set"); process.exit(2); }
const LINK = /magpie web on (http:\/\/127\.0\.0\.1:([1-9]\d{0,4})\/\?k=([A-Za-z0-9._~-]{16,128}))\s*$/;

if (args.slice(1).every((arg) => arg === "--no-open")) {
  const existing = readTarget(home);
  if (existing && (await probe(existing))) {
    console.log(`magpie web is already running at ${existing.url.href}`);
    process.exit(0);
  }
}

const child = spawn(real, args, { stdio: ["inherit", "pipe", "inherit"], env: process.env });
child.on("error", (error) => { console.error(`magpie: could not start ${real}: ${error.message}`); process.exit(127); });
for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
  process.on(signal, () => { try { child.kill(signal); } catch {} });
}
const output = createInterface({ input: child.stdout });
output.on("line", (line) => {
  console.log(line);
  const match = LINK.exec(line.replace(/\x1b\[[0-9;]*m/g, ""));
  if (match && Number(match[2]) <= 65535) {
    try { saveKey(home, match[3]); register(home, Number(match[2]), process.pid); } catch {}
  }
});
const closed = new Promise((resolve) => output.on("close", resolve));
child.on("exit", async (code, signal) => {
  await closed;
  unregister(home, process.pid);
  process.exit(code ?? (signal ? 128 + ({ SIGINT: 2, SIGTERM: 15, SIGHUP: 1 }[signal] || 1) : 1));
});
