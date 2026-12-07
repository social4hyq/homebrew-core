/**
 * Exponential backoff used by both the remote watcher reconnect loop and the
 * per-port tunnel/CONFLICT retry logic (plan §2 "指数退避重连" / §4 "退避重试").
 */
import type { BackoffOptions } from "./types.ts";

/** Deterministic delay for a given (0-based) attempt, capped at maxMs, then jittered. */
export function computeDelay(attempt: number, opts: BackoffOptions): number {
	const n = Math.max(0, attempt);
	const base = Math.min(opts.initialMs * opts.factor ** n, opts.maxMs);
	if (opts.jitter <= 0) return base;
	const spread = base * opts.jitter;
	const delta = (Math.random() * 2 - 1) * spread; // uniform in [-spread, +spread]
	return Math.max(0, Math.round(base + delta));
}

/** Canonical "attempt counter" value after a successful connect/tunnel-up. */
export function resetBackoff(): number {
	return 0;
}
