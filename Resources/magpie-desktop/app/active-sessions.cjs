'use strict';

async function activeSessionCount(readyUrl, backendPid) {
  if (!readyUrl || !backendPid) return null;
  const endpoint = new URL('/api/gateway/trace', readyUrl);
  const key = readyUrl.searchParams.get('k');
  const response = await fetch(endpoint, {
    headers: { Cookie: `magpie_web_${endpoint.port}=${key}` },
    redirect: 'error', signal: AbortSignal.timeout(2000),
  });
  if (!response.ok) return null;
  const trace = await response.json();
  // The console can relay the trace of a different Magpie gateway.
  if (trace.mine !== true || trace.by && trace.by.pid !== backendPid || !Array.isArray(trace.routes)) return null;
  const active = new Set();
  for (const route of trace.routes) {
    if (route.done === false) {
      active.add(route.session ? JSON.stringify([route.agent, route.session]) : route.id);
    }
  }
  return active.size;
}

module.exports = { activeSessionCount };
