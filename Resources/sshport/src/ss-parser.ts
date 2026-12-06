/**
 * Parses `ss -H -ltnp` (primary) and `netstat -ltnp` (fallback, see
 * remote-watch.sh) output into RemoteListener records, and applies the
 * host's owner/port-range/exclude/include policy.
 *
 * ss -H -ltnp column layout (no header row with -H):
 *   State Recv-Q Send-Q Local-Address:Port Peer-Address:Port [users:(("proc",pid=N,fd=M))]
 * The "users:" field is only present when the socket is owned by the
 * connecting SSH user (verified against 172.16.105.2, plan validation #6) —
 * that's the basis of the owner-only filter.
 */
import type { HostConfig, RemoteListener } from "./types.ts";

const USERS_RE = /users:\(\("([^"]+)",pid=(\d+)/;
const NETSTAT_PID_RE = /^(\d+)\/(.+)$/;

/** Splits "addr:port" from the right, since IPv6 addresses contain colons. */
function splitAddrPort(field: string): { addr: string; port: number } | null {
	const idx = field.lastIndexOf(":");
	if (idx === -1) return null;
	const addr = field.slice(0, idx);
	const port = Number(field.slice(idx + 1));
	if (!Number.isInteger(port) || port < 0 || port > 65535) return null;
	return { addr, port };
}

function parseSsLine(line: string): RemoteListener | null {
	const cols = line.trim().split(/\s+/);
	if (cols.length < 4 || cols[0] !== "LISTEN") return null;
	const local = splitAddrPort(cols[3] ?? "");
	if (!local) return null;
	const listener: RemoteListener = { addr: local.addr, port: local.port };
	const rest = line.slice(line.indexOf(cols[3] ?? "") + (cols[3]?.length ?? 0));
	const m = USERS_RE.exec(rest);
	if (m) {
		listener.proc = m[1];
		listener.pid = Number(m[2]);
	}
	return listener;
}

function parseNetstatLine(line: string): RemoteListener | null {
	const cols = line.trim().split(/\s+/);
	if (cols.length < 6) return null;
	if (!cols[0]?.startsWith("tcp")) return null;
	if (cols[5] !== "LISTEN") return null;
	const local = splitAddrPort(cols[3] ?? "");
	if (!local) return null;
	const listener: RemoteListener = { addr: local.addr, port: local.port };
	const pidProg = cols[6];
	if (pidProg && pidProg !== "-") {
		const m = NETSTAT_PID_RE.exec(pidProg);
		if (m) {
			listener.pid = Number(m[1]);
			listener.proc = m[2];
		}
	}
	return listener;
}

/** Parses combined ss/netstat output, ignoring headers, blank lines, and our own tick sentinel. */
export function parseListenerOutput(output: string): RemoteListener[] {
	const listeners: RemoteListener[] = [];
	for (const rawLine of output.split("\n")) {
		const line = rawLine.trimEnd();
		if (!line.trim()) continue;
		if (line.trim() === "--tick--") continue;
		if (line.startsWith("Proto ") || line.startsWith("Active Internet")) continue;
		const listener = parseSsLine(line) ?? parseNetstatLine(line);
		if (listener) listeners.push(listener);
	}
	return listeners;
}

/** Applies ownerOnly / portRange / exclude / include policy, then dedupes by (addr,port). */
export function filterListeners(
	listeners: RemoteListener[],
	config: HostConfig,
): RemoteListener[] {
	const [min, max] = config.portRange;
	const includeSet = new Set(config.include);
	const excludeSet = new Set(config.exclude);
	const seen = new Set<string>();
	const out: RemoteListener[] = [];
	for (const l of listeners) {
		const key = `${l.addr}:${l.port}`;
		if (seen.has(key)) continue;
		if (includeSet.has(l.port)) {
			seen.add(key);
			out.push(l);
			continue;
		}
		if (config.ownerOnly && !l.proc) continue;
		if (excludeSet.has(l.port)) continue;
		if (l.port < min || l.port > max) continue;
		seen.add(key);
		out.push(l);
	}
	return out;
}
