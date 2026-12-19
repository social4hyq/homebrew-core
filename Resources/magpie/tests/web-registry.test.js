// `magpie web` through the formula's wrapper, against a fake magpie.
import { afterEach, expect, test } from "bun:test";
import { spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";

const bun = process.execPath, wrapper = join(import.meta.dir, "..", "magpie.sh"), fake = join(import.meta.dir, "fake-magpie.js");
const homes = [], running = [];
afterEach(() => { running.splice(0).forEach((c) => c.kill("SIGTERM")); homes.splice(0).forEach((h) => rmSync(h, { recursive: true, force: true })); });
const freePort = () => new Promise((res, rej) => { const s = createServer().on("error", rej).listen(0, "127.0.0.1", () => { const { port } = s.address(); s.close(() => res(port)); }); });
const answers = (p, k) => fetch(`http://127.0.0.1:${p}/?k=${k}`, { redirect: "manual" }).then((r) => r.status, () => 0);
const link = (t) => /magpie web on (https?:\/\/\S+)/.exec(t)?.[1];
const until = async (fn, what) => {
  for (let i = 0; i < 100; i += 1) { const v = await fn(); if (v) return v; await Bun.sleep(100); }
  throw new Error("timed out waiting for " + what);
};
function setup() {
  const home = mkdtempSync(join(tmpdir(), "magpie-web-")), real = join(home, "magpie-real"), log = join(home, "starts.log");
  homes.push(home);
  writeFileSync(real, `#!/bin/sh\nexec "${bun}" "${fake}" "$@"\n`, { mode: 0o755 });
  const env = { PATH: process.env.PATH, HOME: home, MAGPIE_REAL: real, MAGPIE_BUN: bun, FAKE_MAGPIE_LOG: log };
  const dir = join(home, ".config/magpie-app"), reg = join(dir, "web.json"), keyFile = join(dir, "web-key");
  const startWeb = async (args = [], extra = {}) => {
    const port = await freePort(), child = spawn("sh", [wrapper, "web", "--addr", `127.0.0.1:${port}`, ...args], { env: { ...env, ...extra }, stdio: ["ignore", "pipe", "pipe"] });
    let out = "";
    running.push(child); child.stdout.on("data", (c) => { out += c; });
    const exited = new Promise((r) => child.on("exit", (code, signal) => r({ code, signal })));
    return { port, exited, output: () => out, stop: async () => (child.kill("SIGTERM"), exited) };
  };
  return {
    home, dir, reg, keyFile, startWeb,
    readReg: () => JSON.parse(readFileSync(reg, "utf8")),
    readKey: () => readFileSync(keyFile, "utf8").trim(),
    starts: () => (existsSync(log) ? readFileSync(log, "utf8").trim().split("\n").map(JSON.parse) : []),
    run: (args, extra = {}) => spawnSync("sh", [wrapper, ...args], { encoding: "utf8", timeout: 20000, env: { ...env, ...extra } }),
    waitReg: () => until(() => existsSync(reg), "the registration"),
  };
}
const withWeb = async (args, extra, fn, init) => {
  const ctx = setup(); if (init) await init(ctx);
  const web = await ctx.startWeb(args, extra);
  try { return await fn(ctx, web); } finally { await web.stop(); }
};
test("non-web passthrough and missing MAGPIE_REAL", () => {
  const ctx = setup();
  expect(ctx.run(["settings", "get", "lang"]).stdout.trim()).toBe("fake-magpie settings get lang");
  expect([ctx.run(["ls"], { FAKE_EXIT: "3" }).status, existsSync(ctx.dir)]).toEqual([3, false]);
  const miss = spawnSync("sh", [wrapper, "web"], { encoding: "utf8", env: { PATH: process.env.PATH, HOME: ctx.home, MAGPIE_BUN: bun } });
  expect([miss.status, miss.stderr.includes("MAGPIE_REAL is not set")]).toEqual([2, true]);
});
test("records output, port, key, modes, and cleans up on stop", () =>
  withWeb(["--no-open"], {}, async (ctx, web) => {
    await ctx.waitReg();
    const printed = link(web.output()), key = new URL(printed).searchParams.get("k"), data = ctx.readReg();
    expect(printed).toMatch(new RegExp(`^http://127\\.0\\.0\\.1:${web.port}/\\?k=[0-9a-f]{64}$`));
    expect([ctx.readKey(), data.version, data.port, data.pid > 0, JSON.stringify(data).includes(key)]).toEqual([key, 1, web.port, true, false]);
    expect([statSync(ctx.keyFile).mode & 0o777, statSync(ctx.dir).mode & 0o777]).toEqual([0o600, 0o700]);
    expect(await until(() => answers(web.port, key), "the page")).toBe(303);
    expect([web.output().includes("the link carries this run's key"), ctx.starts()]).toEqual([true, [["web", "--addr", `127.0.0.1:${web.port}`, "--no-open"]]]);
    expect((await web.stop()).code).toBe(0);
    expect([existsSync(ctx.reg), existsSync(ctx.keyFile), await answers(web.port, key)]).toEqual([false, true, 0]);
  }));
test("forwards exit code and clears registration", () =>
  withWeb([], { FAKE_EXIT: "7" }, async (ctx, web) => {
    expect([(await web.exited).code, existsSync(ctx.reg)]).toEqual([7, false]);
  }));
test("reuses live page for plain runs and starts new one with options", () =>
  withWeb([], {}, async (ctx, first) => {
    await ctx.waitReg();
    const key = ctx.readKey();
    await until(() => answers(first.port, key), "the page");
    for (const args of [["web"], ["web", "--no-open"]]) {
      const r = ctx.run(args);
      expect([r.status, r.stdout.includes(`magpie web is already running at http://127.0.0.1:${first.port}/?k=${key}`)]).toEqual([0, true]);
    }
    expect(ctx.starts().length).toBe(1);
    const second = await ctx.startWeb();
    await until(() => ctx.starts().length === 2 && ctx.readReg().port === second.port, "the second registration");
    await first.stop(); expect(existsSync(ctx.reg)).toBe(true);
    await second.stop(); expect(existsSync(ctx.reg)).toBe(false);
  }));
test("replaces stale registration and rejects wrong key", async () => {
  await withWeb([], {}, async (ctx, web) => {
    await until(() => ctx.starts().length === 1 && ctx.readReg().port === web.port, "the new registration");
    expect(ctx.readKey()).not.toBe("a".repeat(64));
  }, async (ctx) => {
    mkdirSync(ctx.dir, { recursive: true });
    writeFileSync(ctx.reg, JSON.stringify({ version: 1, port: await freePort(), pid: 1 }));
    writeFileSync(ctx.keyFile, "a".repeat(64));
  });
  await withWeb([], {}, async (ctx) => {
    await ctx.waitReg(); writeFileSync(ctx.keyFile, "b".repeat(64));
    const r = ctx.run(["web", "--no-open"], { FAKE_EXIT: "5" });
    expect([r.stdout.includes("already running"), r.status]).toEqual([false, 5]);
  });
});
test("ignores non-loopback or non-http links", { timeout: 30000 }, async () => {
  for (const extra of [{ FAKE_LINK_HOST: "192.168.1.9" }, { FAKE_LINK_SCHEME: "https" }]) {
    await withWeb([], extra, async (ctx, web) => {
      await until(() => link(web.output()), "the link"); await Bun.sleep(400);
      expect([existsSync(ctx.reg), existsSync(ctx.keyFile)]).toEqual([false, false]);
    });
  }
});
test("records coloured link with MAGPIE_WEB_KEY and guards PID ownership", () =>
  withWeb([], { FAKE_COLOR: "1", MAGPIE_WEB_KEY: "kept-key-1234567890-abc" }, async (ctx, web) => {
    await ctx.waitReg();
    expect([ctx.readKey(), await until(() => answers(web.port, "kept-key-1234567890-abc"), "the page")]).toEqual(["kept-key-1234567890-abc", 303]);
    const otherPid = ctx.readReg().pid + 100000;
    writeFileSync(ctx.reg, JSON.stringify({ version: 1, port: 1, pid: otherPid }));
    await web.stop(); expect(ctx.readReg().pid).toBe(otherPid);
  }));
