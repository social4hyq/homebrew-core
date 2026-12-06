/**
 * Remote listener polling over a single long-lived `ssh -T` connection.
 *
 * The remote-side loop (REMOTE_WATCH_SCRIPT) is shipped as a base64 blob
 * inside the ssh command line (not over stdin — stdin is reserved as the
 * heartbeat/quit channel the script itself reads from). Its `read -r -t`
 * call does double duty as both the poll-interval sleep AND the liveness
 * check: when the local ssh process dies, the remote's stdin hits EOF and
 * the loop exits immediately instead of leaking as an orphan (plan
 * validation #7 found a `sleep`-based loop leaks; #8 confirmed this fix).
 */
import { computeDelay, resetBackoff } from "./backoff.ts";
import { filterListeners, parseListenerOutput } from "./ss-parser.ts";
import { sshBaseArgs } from "./auth.ts";
import type { BackoffOptions, HostConfig, RemoteListener, SpawnedProc } from "./types.ts";
import { DEFAULT_BACKOFF } from "./types.ts";

export const REMOTE_WATCH_SCRIPT = `INTERVAL=\${1:-1}
while :; do
  { ss -H -ltnp 2>/dev/null || netstat -ltnp 2>/dev/null; }
  echo '--tick--'
  if read -r -t "$INTERVAL" line; then
    [ "$line" = "quit" ] && exit 0
  else
    rc=$?
    [ "$rc" -gt 128 ] || exit 0
  fi
done`;

const REMOTE_SCRIPT_PATH = "/tmp/.sshport-watch.sh";

/** Base64-embeds REMOTE_WATCH_SCRIPT in a single remote command: write it, then exec it with the poll interval. */
export function buildWatchCommand(intervalSeconds: number, remotePath = REMOTE_SCRIPT_PATH): string {
	const b64 = Buffer.from(REMOTE_WATCH_SCRIPT, "utf8").toString("base64");
	return `echo ${b64} | base64 -d > ${remotePath} && exec sh ${remotePath} ${intervalSeconds}`;
}

/** Splits accumulated stdout on the `--tick--\n` sentinel, returning completed chunks and the (possibly partial) remainder. */
export function splitTicks(buffer: string): { ticks: string[]; rest: string } {
	const parts = buffer.split("--tick--\n");
	const rest = parts.pop() ?? "";
	return { ticks: parts, rest };
}

export interface RemoteWatcherHandlers {
	onTick: (listeners: RemoteListener[], timestamp: number) => void;
	onReconnecting?: (delayMs: number, attempt: number) => void;
	onError?: (message: string) => void;
}

export type SpawnFn = (args: string[]) => SpawnedProc;

function defaultSpawn(args: string[]): SpawnedProc {
	const proc = Bun.spawn(["ssh", ...args], { stdin: "pipe", stdout: "pipe", stderr: "inherit" });
	return proc as unknown as SpawnedProc;
}

const defaultSleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Owns the ssh -T connection to the remote watch loop: spawns it, parses
 * ticks off stdout, and reconnects with exponential backoff on any
 * unexpected exit. The backoff attempt counter only resets once a
 * connection has actually delivered at least one tick — a connection that
 * dies before that (auth failure, host unreachable, sshd rejecting) is a
 * crash-loop and should keep backing off rather than hot-looping.
 */
export class RemoteWatcher {
	private stopped = true;
	private attempt = 0;
	private proc?: SpawnedProc;

	constructor(
		private host: string,
		private keyPath: string,
		private config: HostConfig,
		private handlers: RemoteWatcherHandlers,
		private spawnFn: SpawnFn = defaultSpawn,
		private backoffOpts: BackoffOptions = DEFAULT_BACKOFF,
		private sleepFn: (ms: number) => Promise<void> = defaultSleep,
	) {}

	async start(): Promise<void> {
		this.stopped = false;
		void this.runLoop();
	}

	private async runLoop(): Promise<void> {
		while (!this.stopped) {
			let sawTick = false;
			try {
				sawTick = (await this.connectOnce()).sawTick;
			} catch (err) {
				this.handlers.onError?.((err as Error).message);
			}
			if (this.stopped) return;

			if (sawTick) {
				this.attempt = resetBackoff();
				continue; // a session that delivered data isn't a crash-loop; retry immediately
			}
			const delay = computeDelay(this.attempt, this.backoffOpts);
			this.handlers.onReconnecting?.(delay, this.attempt + 1);
			this.attempt++;
			await this.sleepFn(delay);
		}
	}

	private async connectOnce(): Promise<{ sawTick: boolean }> {
		const intervalSeconds = Math.max(1, Math.round(this.config.interval / 1000));
		const args = [
			...sshBaseArgs({ keyPath: this.keyPath, port: this.config.sshPort }),
			"-T",
			"-o",
			"ServerAliveInterval=15",
			"-o",
			"ServerAliveCountMax=3",
			this.host,
			buildWatchCommand(intervalSeconds),
		];
		const proc = this.spawnFn(args);
		this.proc = proc;

		let buffer = "";
		let sawTick = false;
		const reader = proc.stdout.getReader();
		const decoder = new TextDecoder();
		try {
			for (;;) {
				const { done, value } = await reader.read();
				if (done) break;
				buffer += decoder.decode(value, { stream: true });
				const { ticks, rest } = splitTicks(buffer);
				buffer = rest;
				for (const tick of ticks) {
					sawTick = true;
					const listeners = filterListeners(parseListenerOutput(tick), this.config);
					this.handlers.onTick(listeners, Date.now());
				}
			}
		} finally {
			reader.releaseLock();
		}
		await proc.exited;
		this.proc = undefined;
		return { sawTick };
	}

	/**
	 * Signals the remote loop to exit via its stdin heartbeat channel and
	 * marks the watcher stopped so runLoop won't reconnect. Deliberately
	 * does NOT block on `proc.exited` — the remote is expected to close its
	 * own stdout once it sees "quit", which unblocks connectOnce()'s read
	 * loop on its own; waiting here too would make stop() hang if the
	 * remote is unresponsive.
	 */
	async stop(): Promise<void> {
		this.stopped = true;
		if (this.proc) {
			try {
				this.proc.stdin.write("quit\n");
				this.proc.stdin.end();
			} catch {
				// process may already be gone
			}
		}
	}
}
