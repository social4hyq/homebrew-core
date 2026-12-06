/**
 * Daemon status/pidfile persistence.
 *
 * `--daemon` mode has no unix-domain-socket IPC to talk to (plan validation
 * #1: this machine's filesystem rejects the hardlink `link()` that ssh's
 * ControlMaster — and any other mux-style unix socket — needs). So `status`
 * and `stop` are plain files instead: a JSON snapshot written atomically
 * (tmp + rename, same pattern as config.ts) and a pidfile the way any
 * traditional unix daemon does it.
 */
import { mkdir, rename, unlink } from "node:fs/promises";
import { join } from "node:path";
import type { StatusSnapshot } from "./types.ts";

function sanitize(host: string): string {
	return host.replace(/[^A-Za-z0-9@._-]/g, "_");
}

/** `<baseDir>/<sanitized host>/` — baseDir is normally $XDG_STATE_HOME/sshport or ~/.local/state/sshport, injected by the caller. */
export function hostStateDir(baseDir: string, host: string): string {
	return join(baseDir, sanitize(host));
}

export function statusPath(baseDir: string, host: string): string {
	return join(hostStateDir(baseDir, host), "status.json");
}

export function pidfilePath(baseDir: string, host: string): string {
	return join(hostStateDir(baseDir, host), "daemon.pid");
}

// Monotonic per-process counter so concurrent atomicWrite() calls to the same path (e.g. a
// burst of status updates as tunnels come up) never collide on the same tmp filename — a
// hash of just the target path isn't unique per *call*, only per *path*, and two racing
// writes sharing one tmp file means the second's rename() fails ENOENT once the first has
// already consumed it (found live against 172.16.105.2: rapid CONNECTING->CONFLICT->ACTIVE
// transitions each trigger a writeStatus, and they raced).
let tmpCounter = 0;

async function atomicWrite(path: string, contents: string): Promise<void> {
	const dir = join(path, "..");
	await mkdir(dir, { recursive: true });
	const tmpPath = join(dir, `.${Bun.hash(path).toString(36)}.${process.pid}.${tmpCounter++}.tmp`);
	await Bun.write(tmpPath, contents);
	try {
		await rename(tmpPath, path);
	} catch (err) {
		await unlink(tmpPath).catch(() => {});
		throw err;
	}
}

export async function writeStatus(path: string, snapshot: StatusSnapshot): Promise<void> {
	await atomicWrite(path, `${JSON.stringify(snapshot, null, "\t")}\n`);
}

export async function readStatus(path: string): Promise<StatusSnapshot | null> {
	const file = Bun.file(path);
	if (!(await file.exists())) return null;
	return (await file.json()) as StatusSnapshot;
}

export async function writePidfile(path: string, pid: number): Promise<void> {
	await atomicWrite(path, `${pid}\n`);
}

export async function readPidfile(path: string): Promise<number | null> {
	const file = Bun.file(path);
	if (!(await file.exists())) return null;
	const text = (await file.text()).trim();
	const pid = Number(text);
	return Number.isInteger(pid) ? pid : null;
}

/** `kill(pid, 0)` — sends no signal, just checks whether the process exists and we have permission to signal it. */
export function isAlive(pid: number): boolean {
	try {
		process.kill(pid, 0);
		return true;
	} catch {
		return false;
	}
}

/**
 * Reads the pidfile and, if the process is actually alive, sends it
 * SIGTERM. A missing pidfile or a stale (dead) pid is reported as
 * `stopped: false` rather than thrown — both are "nothing to stop", not
 * error conditions the caller needs to handle specially.
 */
export async function stopByPidfile(
	path: string,
	signal: NodeJS.Signals = "SIGTERM",
): Promise<{ stopped: boolean; pid?: number }> {
	const pid = await readPidfile(path);
	if (pid === null) return { stopped: false };
	if (!isAlive(pid)) return { stopped: false, pid };
	process.kill(pid, signal);
	return { stopped: true, pid };
}
