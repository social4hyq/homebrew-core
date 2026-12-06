/**
 * Per-port state machine + tick reconciliation.
 *
 *   remote appears -> PENDING -(bind probe ok)-> CONNECTING -(tunnel up)-> ACTIVE
 *                         |                           |                     |
 *                         +-(bind probe EADDRINUSE)-> CONFLICT <------------+ (tunnel dies)
 *                         |                           |                     |
 *                         +-(ssh spawn/auth failure,-> FAILED <-------------+
 *                            or maxTunnels exceeded)    |   ^
 *                                             (backoff elapsed, retry)
 *                                                       v   |
 *                                                    PENDING
 *
 *   any state --(remote gone 2 consecutive ticks / explicit stop)--> TEARDOWN (terminal)
 *
 * Debounce policy (plan §2): a remote listener appearing is acted on the
 * same tick it's first seen; a remote listener disappearing only tears the
 * tunnel down after 2 consecutive ticks without it, so a dev-server restart
 * (e.g. vite HMR reload) that blips the listener for one tick doesn't yank
 * the tunnel.
 */
import { computeDelay } from "./backoff.ts";
import { DEFAULT_BACKOFF, type PortState, type RemoteListener, type TunnelInfo } from "./types.ts";

const DISAPPEAR_TICKS_THRESHOLD = 2;

const EDGES: Record<PortState, readonly PortState[]> = {
	// PENDING -> FAILED covers rejections that never reach a bind probe (e.g. maxTunnels exceeded).
	PENDING: ["CONNECTING", "CONFLICT", "FAILED", "TEARDOWN"],
	CONNECTING: ["ACTIVE", "CONFLICT", "FAILED", "TEARDOWN"],
	ACTIVE: ["FAILED", "TEARDOWN"],
	CONFLICT: ["PENDING", "TEARDOWN"],
	FAILED: ["PENDING", "TEARDOWN"],
	TEARDOWN: [],
};

/**
 * Applies a single legal state transition. Throws on an edge that isn't in
 * the diagram above — that's a bug in the caller, not a runtime condition to
 * degrade gracefully from.
 */
export function transition(info: TunnelInfo, to: PortState, now: number, error?: string): TunnelInfo {
	const allowed = EDGES[info.state];
	if (!allowed.includes(to)) {
		throw new Error(`illegal sshport state transition: ${info.state} -> ${to} (port ${info.port})`);
	}

	const base: TunnelInfo = { ...info, state: to, since: now };

	if (to === "CONFLICT" || to === "FAILED") {
		const attempt = info.attempt + 1;
		return {
			...base,
			attempt,
			nextRetryAt: now + computeDelay(attempt - 1, DEFAULT_BACKOFF),
			lastError: error ?? info.lastError,
		};
	}
	if (to === "ACTIVE") {
		return { ...base, attempt: 0, nextRetryAt: undefined, lastError: undefined };
	}
	// PENDING (retry), CONNECTING, TEARDOWN: clear any pending retry timer.
	return { ...base, nextRetryAt: undefined };
}

export interface ReconcileResult {
	next: Map<number, TunnelInfo>;
	/** Freshly-discovered ports this tick — caller should kick off a bind probe for each. */
	toStart: TunnelInfo[];
	/** Ports torn down this tick (remote listener absent for 2 consecutive ticks) — caller should kill the tunnel process. */
	toStop: TunnelInfo[];
}

/**
 * Folds one watcher tick's remote listener snapshot into the previous
 * per-port state map. Pure function — no side effects, no probing, no
 * spawning; callers act on `toStart`/`toStop`.
 */
export function reconcileTick(
	prev: ReadonlyMap<number, TunnelInfo>,
	listeners: readonly RemoteListener[],
	now: number,
): ReconcileResult {
	const next = new Map<number, TunnelInfo>();
	const toStart: TunnelInfo[] = [];
	const toStop: TunnelInfo[] = [];
	const presentByPort = new Map(listeners.map((l) => [l.port, l] as const));

	for (const [port, info] of prev) {
		const seenNow = presentByPort.get(port);
		if (seenNow) {
			next.set(port, {
				...info,
				remote: seenNow,
				presentTicks: info.presentTicks + 1,
				absentTicks: 0,
			});
			continue;
		}
		const absentTicks = info.absentTicks + 1;
		if (absentTicks >= DISAPPEAR_TICKS_THRESHOLD) {
			toStop.push(transition(info, "TEARDOWN", now));
			continue; // dropped from `next`
		}
		next.set(port, { ...info, absentTicks });
	}

	for (const listener of listeners) {
		if (prev.has(listener.port)) continue;
		const info: TunnelInfo = {
			port: listener.port,
			state: "PENDING",
			remote: listener,
			since: now,
			presentTicks: 1,
			absentTicks: 0,
			attempt: 0,
		};
		next.set(listener.port, info);
		toStart.push(info);
	}

	return { next, toStart, toStop };
}
