/**
 * Shared types for sshport.
 *
 * Naming follows the plan's state machine:
 *   remote appears -> PENDING -> (bind probe) -> CONNECTING -> ACTIVE
 *                                    |                |  remote disappears
 *                                    +-> CONFLICT <----+ (retry with backoff)
 *                                    +-> FAILED   <----+ (restart with backoff)
 *                                                       v
 *                                                   TEARDOWN -> removed
 */

/** A single remote TCP listener discovered via `ss -ltnp` / `netstat -ltnp`. */
export interface RemoteListener {
	/** Bind address as reported by ss, e.g. "127.0.0.1" or "0.0.0.0". */
	addr: string;
	port: number;
	/** Process name, only present when ss could attribute the socket to the SSH user (owner-only filter). */
	proc?: string;
	pid?: number;
}

export type PortState =
	| "PENDING"
	| "CONNECTING"
	| "ACTIVE"
	| "CONFLICT"
	| "FAILED"
	| "TEARDOWN";

export interface TunnelInfo {
	port: number;
	state: PortState;
	remote: RemoteListener;
	/** ms timestamp of last state transition. */
	since: number;
	/** Consecutive tick count used for appear/disappear debouncing. */
	presentTicks: number;
	absentTicks: number;
	/** Number of consecutive failures, drives backoff. */
	attempt: number;
	nextRetryAt?: number;
	lastError?: string;
}

export interface HostConfig {
	portRange: [number, number];
	exclude: number[];
	include: number[];
	/** Poll interval in ms for the remote watcher tick. */
	interval: number;
	maxTunnels: number;
	/** Only forward ports ss/netstat could attribute to the logged-in SSH user. */
	ownerOnly: boolean;
	/** Local bind address for tunnels; defaults to 127.0.0.1 (opt-in to widen). */
	bindAddr: string;
	/** ssh -p target; undefined means "let ssh/ssh_config decide" (usually 22). */
	sshPort?: number;
}

/** On-disk config: each host may override any subset of HostConfig fields; getHostConfig() fills the rest from DEFAULT_HOST_CONFIG. */
export interface SshportConfig {
	hosts: Record<string, Partial<HostConfig>>;
}

export const DEFAULT_HOST_CONFIG: HostConfig = {
	portRange: [1024, 65535],
	exclude: [22],
	include: [],
	interval: 1000,
	maxTunnels: 16,
	ownerOnly: true,
	bindAddr: "127.0.0.1",
};

/** Diff event describing why a port entered/left the watched set on a given tick. */
/** Serialized snapshot written to <state dir>/status.json for `sshport status` / `--daemon` to read (plan §6 — no unix sockets, see validation #1). */
export interface StatusSnapshot {
	host: string;
	pid: number;
	startedAt: number;
	updatedAt: number;
	tunnels: Array<{
		port: number;
		state: PortState;
		remoteProc?: string;
		since: number;
		attempt: number;
		lastError?: string;
	}>;
}

export interface WatcherTick {
	listeners: RemoteListener[];
	timestamp: number;
}

/**
 * Narrow slice of Bun.Subprocess that watcher.ts / tunnel.ts depend on —
 * kept minimal and separately typed so tests can substitute a fake process
 * (ReadableStream + a stdin recorder) without pulling in real Bun.spawn.
 */
export interface SpawnedProc {
	stdout: ReadableStream<Uint8Array>;
	stdin: { write(data: string): number; end(): void };
	/** Only populated for processes spawned with stderr: "pipe" (tunnel.ts uses it to detect port conflicts). */
	stderr?: ReadableStream<Uint8Array>;
	exited: Promise<number>;
	kill(signal?: number | NodeJS.Signals): void;
}

export interface BackoffOptions {
	initialMs: number;
	maxMs: number;
	factor: number;
	/** 0..1 fraction of jitter applied on top of the deterministic delay. */
	jitter: number;
}

export const DEFAULT_BACKOFF: BackoffOptions = {
	initialMs: 1000,
	maxMs: 30000,
	factor: 2,
	jitter: 0.2,
};
