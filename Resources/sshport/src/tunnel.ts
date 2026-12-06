/**
 * Per-port `ssh -N -L` tunnel process.
 *
 * One ssh child per forwarded port (plan §3: mux/`ssh -O forward` is
 * unavailable on this machine — validation #1 — so there's no way to add a
 * `-L` to an already-running ssh; each port gets independent lifecycle and
 * failure isolation instead). `ExitOnForwardFailure=yes` makes a bind
 * failure exit near-instantly with a recognizable stderr message
 * (validation #5), which is what lets us tell "local port already taken"
 * apart from any other connection failure.
 */
import { sshBaseArgs } from "./auth.ts";
import { parseSshForwardError } from "./portguard.ts";
import type { SpawnedProc } from "./types.ts";

export interface TunnelArgsOptions {
	host: string;
	keyPath: string;
	port: number;
	bindAddr: string;
	/** The RemoteListener's reported bind address (e.g. "127.0.0.1", "[::1]", "*", "[::]") — normalized below to pick the right connect target. */
	remoteAddr: string;
	/** ssh -p target for reaching `host`; undefined lets ssh/ssh_config decide. */
	sshPort?: number;
}

/**
 * A remote listener's reported address is only ever useful for telling
 * apart "this is an IPv4 socket" from "this is an IPv6 socket" — wildcard
 * binds (0.0.0.0, *, ::, [::]) aren't valid ssh -L connect targets, and
 * sshport only ever forwards loopback-bound dev servers anyway, so every
 * form collapses to the matching loopback address.
 *
 * Found live against 172.16.105.2: a node dev server bound to ::1 only
 * produced a tunnel that ssh reported ACTIVE, but every connection reset,
 * because the tunnel was unconditionally targeting the remote's IPv4
 * 127.0.0.1 where nothing was listening.
 */
function remoteConnectTarget(remoteAddr: string): string {
	const bare = remoteAddr.replace(/^\[|\]$/g, "");
	return bare.includes(":") ? "[::1]" : "127.0.0.1";
}

export function buildTunnelArgs(opts: TunnelArgsOptions): string[] {
	return [
		...sshBaseArgs({ keyPath: opts.keyPath, port: opts.sshPort }),
		"-N",
		"-T",
		"-o",
		"ExitOnForwardFailure=yes",
		"-o",
		"ServerAliveInterval=15",
		"-o",
		"ServerAliveCountMax=3",
		"-o",
		"ConnectTimeout=10",
		"-o",
		"BatchMode=yes",
		"-L",
		`${opts.bindAddr}:${opts.port}:${remoteConnectTarget(opts.remoteAddr)}:${opts.port}`,
		opts.host,
	];
}

export interface TunnelHandlers {
	onUp: () => void;
	onConflict: (detail: string) => void;
	onFailed: (detail: string) => void;
	/** Process died after having reported onUp — was healthy, then wasn't. */
	onExit: (code: number | null) => void;
}

export type SpawnFn = (args: string[]) => SpawnedProc;

function defaultSpawn(args: string[]): SpawnedProc {
	const proc = Bun.spawn(["ssh", ...args], { stdin: "ignore", stdout: "ignore", stderr: "pipe" });
	return proc as unknown as SpawnedProc;
}

/** Default grace period: `ssh -N -L` on a taken port exits near-instantly; 300ms is ample margin without stalling startup. */
const DEFAULT_SETTLE_MS = 300;

/**
 * Manages a single port's ssh tunnel process: spawns it, races "did it
 * settle into a running state" against "did it exit immediately", and
 * classifies an early exit as a conflict vs. some other failure by
 * inspecting stderr (see portguard.parseSshForwardError).
 */
export class PortTunnel {
	private proc?: SpawnedProc;
	private stopped = false;

	constructor(
		private host: string,
		private keyPath: string,
		private port: number,
		private bindAddr: string,
		private remoteAddr: string,
		private handlers: TunnelHandlers,
		private spawnFn: SpawnFn = defaultSpawn,
		private settleMs: number = DEFAULT_SETTLE_MS,
		private sshPort?: number,
	) {}

	async start(): Promise<void> {
		this.stopped = false;
		const proc = this.spawnFn(
			buildTunnelArgs({
				host: this.host,
				keyPath: this.keyPath,
				port: this.port,
				bindAddr: this.bindAddr,
				remoteAddr: this.remoteAddr,
				sshPort: this.sshPort,
			}),
		);
		this.proc = proc;

		const stderrPromise: Promise<string> = proc.stderr ? new Response(proc.stderr).text() : Promise.resolve("");

		const settled = new Promise<"settled">((resolve) => {
			setTimeout(() => resolve("settled"), this.settleMs);
		});
		const exitedFirst = proc.exited.then(() => "exited" as const);

		const outcome = await Promise.race([settled, exitedFirst]);

		if (outcome === "exited") {
			const [code, stderrText] = await Promise.all([proc.exited, stderrPromise]);
			const detail = stderrText.trim();
			if (parseSshForwardError(detail).conflict) {
				this.handlers.onConflict(detail);
			} else {
				this.handlers.onFailed(detail || `ssh exited ${code}`);
			}
			this.proc = undefined;
			return;
		}

		// Still running past the settle window: the tunnel is up.
		this.handlers.onUp();
		void proc.exited.then(async (code) => {
			this.proc = undefined;
			if (this.stopped) return; // expected death from stop()
			await stderrPromise; // best-effort — may be empty for a healthy tunnel killed by e.g. a network drop
			this.handlers.onExit(code);
		});
	}

	async stop(): Promise<void> {
		this.stopped = true;
		this.proc?.kill();
	}
}
