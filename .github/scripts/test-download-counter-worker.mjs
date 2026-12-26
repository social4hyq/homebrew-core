import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import worker, { resetRateLimits } from "./download_counter_worker.mjs";

const schema = readFileSync(new URL("./download_counter_schema.sql", import.meta.url), "utf8");
const sqlite = new DatabaseSync(":memory:");
sqlite.exec(schema);

const db = {
  prepare(sql) {
    let params = [];
    return {
      bind(...args) {
        params = args;
        return this;
      },
      async run() {
        sqlite.prepare(sql).run(...params);
        return { success: true };
      },
      async all() {
        return { success: true, results: sqlite.prepare(sql).all(...params) };
      },
    };
  },
};

const env = { DOWNLOAD_DB: db };

function hit(body, headers = {}) {
  return worker.fetch(
    new Request("https://counter.example.workers.dev/hit", {
      method: "POST",
      body: typeof body === "string" ? body : JSON.stringify(body),
      headers: {
        "Content-Type": "text/plain;charset=UTF-8",
        "User-Agent": "Mozilla/5.0 (HarmonyOS; OpenHarmony) Chrome/132.0",
        "CF-Connecting-IP": "203.0.113.1",
        ...headers,
      },
    }),
    env,
    {},
  );
}

async function stats() {
  const res = await worker.fetch(new Request("https://counter.example.workers.dev/stats.json"), env, {});
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("access-control-allow-origin"), "*");
  return (await res.json()).apps;
}

resetRateLimits();
let r = await hit({ app: "bruno-desktop", v: "4.4.0", src: "atomgit" });
assert.equal(r.status, 204);
assert.equal(r.headers.get("access-control-allow-origin"), "*");
await hit({ app: "bruno-desktop", v: "4.4.0", src: "atomgit" });
await hit({ app: "bruno-desktop", v: "4.4.0", src: "github" });
await hit({ app: "zed-desktop", v: "1.33.0", src: "atomgit" });

await Promise.all(
  Array.from({ length: 20 }, (_, i) =>
    hit({ app: "zed-desktop", v: "1.33.0", src: "github" }, { "CF-Connecting-IP": `198.51.100.${i + 1}` })
  )
);

let apps = await stats();
assert.deepEqual(apps["bruno-desktop"], { total: 3, atomgit: 2, github: 1 });
assert.deepEqual(apps["zed-desktop"], { total: 21, atomgit: 1, github: 20 });

const beforeInvalid = (await stats())["bruno-desktop"].total;
for (const bad of [
  { app: "../etc", v: "4.4.0", src: "atomgit" },
  { app: "bruno-desktop", v: "bad v\n", src: "atomgit" },
  { app: "bruno-desktop", v: "4.4.0", src: "ftp" },
  { app: "bruno-desktop", v: "", src: "atomgit" },
  { app: "bruno-desktop" },
]) {
  const res = await hit(bad);
  assert.equal(res.status, 400);
}
assert.equal((await hit("{not json")).status, 400);
assert.equal((await stats())["bruno-desktop"].total, beforeInvalid);

await hit({ app: "bruno-desktop", v: "4.4.0", src: "atomgit" }, { "User-Agent": "curl/8.10.1" });
await hit({ app: "bruno-desktop", v: "4.4.0", src: "atomgit" }, { "User-Agent": "SomeBot/1.0" });
await hit({ app: "bruno-desktop", v: "4.4.0", src: "atomgit" }, { "Sec-Purpose": "prefetch" });
assert.equal((await stats())["bruno-desktop"].total, beforeInvalid);

resetRateLimits();
const statuses = [];
for (let i = 0; i < 12; i++) {
  statuses.push((await hit({ app: "orca-desktop", v: "1.4.321", src: "atomgit" })).status);
}
assert.equal(statuses.slice(0, 10).filter((s) => s === 204).length, 10);
assert.deepEqual(statuses.slice(10), [429, 429]);
assert.equal((await stats())["orca-desktop"].total, 10);

const health = await worker.fetch(new Request("https://counter.example.workers.dev/health"), env, {});
assert.equal(health.status, 200);
const notFound = await worker.fetch(new Request("https://counter.example.workers.dev/go"), env, {});
assert.equal(notFound.status, 404);

sqlite.close();
console.log("test-download-counter-worker: ok");
