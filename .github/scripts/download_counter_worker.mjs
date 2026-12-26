const APP_RE = /^[a-z0-9][a-z0-9-]{0,63}$/;
const VERSION_RE = /^[0-9A-Za-z][0-9A-Za-z._-]{0,63}$/;
const SOURCES = new Set(["atomgit", "github"]);
const BOT_UA_RE = /bot|crawl|spider|slurp|preview|headless|phantom|python|curl|wget|go-http-client|okhttp/i;

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
};

const UPSERT_SQL = `
  INSERT INTO download_clicks (app, version, source, clicks, updated_at)
  VALUES (?, ?, ?, 1, ?)
  ON CONFLICT(app, version, source)
  DO UPDATE SET clicks = clicks + 1, updated_at = excluded.updated_at
`;

const rateBuckets = new Map();
const RATE_WINDOW_MS = 60_000;
const RATE_MAX_PER_WINDOW = 10;

export function resetRateLimits() {
  rateBuckets.clear();
}

function jsonResponse(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json; charset=utf-8", ...extraHeaders },
  });
}

function shouldSkipCount(request) {
  const ua = request.headers.get("user-agent") || "";
  if (BOT_UA_RE.test(ua)) return true;
  const purpose = `${request.headers.get("purpose") || ""} ${request.headers.get("sec-purpose") || ""}`.toLowerCase();
  return purpose.includes("prefetch") || purpose.includes("prerender");
}

function checkRateLimit(key, now = Date.now()) {
  const cutoff = now - RATE_WINDOW_MS;
  if (rateBuckets.size > 5000) {
    for (const [k, stamps] of rateBuckets) {
      const kept = stamps.filter((t) => t > cutoff);
      if (kept.length) rateBuckets.set(k, kept);
      else rateBuckets.delete(k);
    }
  }
  const stamps = (rateBuckets.get(key) || []).filter((t) => t > cutoff);
  if (stamps.length >= RATE_MAX_PER_WINDOW) {
    rateBuckets.set(key, stamps);
    return false;
  }
  stamps.push(now);
  rateBuckets.set(key, stamps);
  return true;
}

export default {
  async fetch(request, env) {
    try {
      const url = new URL(request.url);
      if (request.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: CORS_HEADERS });
      }
      if (request.method === "GET" && url.pathname === "/health") {
        return jsonResponse({ ok: true, service: "harmonybrew-download-counter" }, 200, { "Cache-Control": "no-store" });
      }
      if (request.method === "GET" && url.pathname === "/stats.json") {
        const result = await env.DOWNLOAD_DB
          .prepare("SELECT app, source, SUM(clicks) AS clicks FROM download_clicks GROUP BY app, source")
          .all();
        const apps = {};
        for (const row of result.results || []) {
          if (!apps[row.app]) apps[row.app] = { total: 0, atomgit: 0, github: 0 };
          const count = Number(row.clicks) || 0;
          apps[row.app].total += count;
          if (row.source === "atomgit" || row.source === "github") apps[row.app][row.source] += count;
        }
        return jsonResponse({ apps }, 200, { "Cache-Control": "no-store" });
      }
      if (request.method === "POST" && url.pathname === "/hit") {
        const raw = await request.text();
        if (raw.length > 512) return jsonResponse({ error: "payload too large" }, 413);
        let data;
        try {
          data = JSON.parse(raw);
        } catch {
          return jsonResponse({ error: "invalid json" }, 400);
        }
        const app = data && data.app;
        const version = data && data.v;
        const source = data && data.src;
        if (
          typeof app !== "string" || !APP_RE.test(app) ||
          typeof version !== "string" || !VERSION_RE.test(version) ||
          typeof source !== "string" || !SOURCES.has(source)
        ) {
          return jsonResponse({ error: "invalid payload" }, 400);
        }
        if (shouldSkipCount(request)) {
          return new Response(null, { status: 204, headers: { ...CORS_HEADERS, "Cache-Control": "no-store" } });
        }
        const ip = request.headers.get("cf-connecting-ip") || "unknown";
        if (!checkRateLimit(`${ip}|${app}|${source}`)) {
          return jsonResponse({ error: "rate limited" }, 429, { "Retry-After": "60" });
        }
        await env.DOWNLOAD_DB
          .prepare(UPSERT_SQL)
          .bind(app, version, source, new Date().toISOString())
          .run();
        return new Response(null, { status: 204, headers: { ...CORS_HEADERS, "Cache-Control": "no-store" } });
      }
      return jsonResponse({ error: "not found" }, 404);
    } catch (err) {
      console.error("download counter error", err);
      return jsonResponse({ error: "internal error" }, 500);
    }
  },
};
