// Stand-in for the magpie binary (FAKE_MAGPIE_LOG, FAKE_LINK_HOST, FAKE_LINK_SCHEME, FAKE_COLOR, FAKE_EXIT).
import { randomBytes } from "node:crypto";
import { appendFileSync } from "node:fs";
import { createServer } from "node:http";

const args = process.argv.slice(2);
if (process.env.FAKE_MAGPIE_LOG) appendFileSync(process.env.FAKE_MAGPIE_LOG, JSON.stringify(args) + "\n");
if (args[0] !== "web") { console.log("fake-magpie " + args.join(" ")); process.exit(Number(process.env.FAKE_EXIT || 0)); }
const key = process.env.MAGPIE_WEB_KEY || randomBytes(32).toString("hex");
const [host, port] = (args.includes("--addr") ? args[args.indexOf("--addr") + 1] : "127.0.0.1:0").split(":");
const server = createServer((req, res) => {
  res.writeHead(new URL(req.url, "http://x").searchParams.get("k") === key ? 303 : 401, { location: "/" }).end();
});
server.listen(Number(port), host, () => {
  const text = `● magpie web on ${process.env.FAKE_LINK_SCHEME || "http"}://${process.env.FAKE_LINK_HOST || host}:${server.address().port}/?k=${key}`;
  console.log(process.env.FAKE_COLOR ? `\x1b[32m${text}\x1b[0m` : text);
  console.log("  the link carries this run's key · Ctrl-C to stop");
  if (process.env.FAKE_EXIT) process.exit(Number(process.env.FAKE_EXIT));
});
for (const sig of ["SIGTERM", "SIGINT"]) process.on(sig, () => process.exit(0));
