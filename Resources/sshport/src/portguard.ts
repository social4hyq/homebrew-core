/**
 * Local port conflict detection.
 *
 * This machine's `netstat`/`ss` can't see the sandbox's own listening
 * sockets (plan validation #3), so a bind()-then-close() probe is the only
 * reliable pre-flight check (validation #4: EADDRINUSE(98) even with
 * SO_REUSEADDR). There's an inherent TOCTOU gap between that probe and ssh
 * actually claiming the port, so the ssh child's own stderr is the
 * authoritative signal — parseSshForwardError() matches the exact text
 * captured against this host (validation #5).
 */
import { createServer } from "node:net";
import { paint, SGR } from "./theme.ts";

export type PortProbeResult =
	| { free: true; port: number; addr: string }
	| { free: false; port: number; addr: string; code: string };

/** Binds to (addr,port) and immediately releases it. Never leaves the port held. */
export function probePort(port: number, addr: string): Promise<PortProbeResult> {
	return new Promise((resolve) => {
		const srv = createServer();
		srv.once("error", (err: NodeJS.ErrnoException) => {
			resolve({ free: false, port, addr, code: err.code ?? "EUNKNOWN" });
		});
		srv.once("listening", () => {
			srv.close(() => resolve({ free: true, port, addr }));
		});
		srv.listen(port, addr);
	});
}

const CONFLICT_MARKERS = [/address in use/i, /could not request local forwarding/i];

/** Classifies an `ssh -N -L ...` child's stderr as a local-port conflict vs. some other failure (auth, DNS, ...). */
export function parseSshForwardError(stderr: string): { conflict: boolean } {
	return { conflict: CONFLICT_MARKERS.some((re) => re.test(stderr)) };
}

let lsofPathCache: string | null | undefined;

/** Cached PATH lookup — doctor and the conflict-warning both want to know this without re-probing PATH every call. */
export function isLsofAvailable(): boolean {
	if (lsofPathCache === undefined) lsofPathCache = Bun.which("lsof");
	return lsofPathCache !== null;
}

export type LsofRunner = (port: number) => Promise<string>;

async function defaultRunLsof(port: number): Promise<string> {
	const proc = Bun.spawn(["lsof", `-iTCP:${port}`, "-sTCP:LISTEN", "-n", "-P"], {
		stdout: "pipe",
		stderr: "ignore",
	});
	const [text] = await Promise.all([new Response(proc.stdout).text(), proc.exited]);
	return text;
}

/**
 * Identifies the process holding `port` via `lsof`, formatted as "<command>
 * (pid <n>)". Returns undefined if lsof is unavailable, the port is free,
 * or output couldn't be parsed.
 *
 * `runLsof` is injectable so the parsing logic is unit-testable against
 * fixed lsof output — this machine's app sandbox turns out to be invisible
 * to the real `lsof` binary too (verified live: it can't even see sshd on
 * port 22), so a test that shells out to the real binary against a
 * same-sandbox listener can't validate the parsing here, only elsewhere.
 */
export async function detectOccupant(port: number, runLsof: LsofRunner = defaultRunLsof): Promise<string | undefined> {
	if (!isLsofAvailable()) return undefined;
	try {
		const text = await runLsof(port);
		const dataLine = text.trim().split("\n")[1]; // line 0 is the header (COMMAND PID USER ...)
		if (!dataLine) return undefined;
		const cols = dataLine.trim().split(/\s+/);
		const [command, pid] = cols;
		if (!command || !pid || !/^\d+$/.test(pid)) return undefined;
		return `${command} (pid ${pid})`;
	} catch {
		return undefined;
	}
}

export interface ConflictWarningInput {
	port: number;
	/** Process name on the remote side that's waiting to be forwarded (from RemoteListener.proc). */
	remoteProc?: string;
	lsofAvailable: boolean;
	/** "<proc> (pid <n>)"-style description of the local occupant, when `lsof` was able to identify it. */
	occupant?: string;
	retryInSeconds: number;
}

export interface ConflictWarningStyle {
	color: boolean;
}

/**
 * Formats the user-facing conflict warning. The port number is never
 * negotiable — sshport's contract is "remote 5173 == local 5173" (plan
 * requirement), so this message only ever helps the user free the port or
 * identify what's holding it, never proposes an alternate port.
 *
 * `style` is optional and defaults to plain text — every call site that
 * predates the theme redesign keeps working unchanged. When enabled, color
 * is applied only to whole tokens that already exist in the plain string
 * (never inserted mid-token), so `stripAnsi(buildConflictWarning(i, {color:
 * true})) === buildConflictWarning(i)` always holds — every plain-text
 * assertion remains a valid spec for the colored output too.
 */
export function buildConflictWarning(input: ConflictWarningInput, style: ConflictWarningStyle = { color: false }): string {
	const { port, remoteProc, lsofAvailable, occupant, retryInSeconds } = input;
	const { color } = style;
	const remoteLabel = remoteProc ? `remote "${remoteProc}"` : "the remote dev server";

	const headline = `⚠ local port ${port} is already in use — cannot forward ${remoteLabel} to it.`;
	const lines = [
		paint(headline, SGR.BOLD_YELLOW, color),
		paint("sshport keeps the port number fixed and will not pick a different one.", SGR.GRAY, color),
	];

	if (occupant) {
		lines.push(`${paint("  occupied by: ", SGR.GRAY, color)}${paint(occupant, SGR.BOLD_YELLOW, color)}`);
	} else if (lsofAvailable) {
		const cmd = `lsof -iTCP:${port} -sTCP:LISTEN -n -P`;
		lines.push(
			`${paint("  run: ", SGR.GRAY, color)}${paint(cmd, SGR.CYAN, color)}${paint("   # identify what's holding it", SGR.GRAY, color)}`,
		);
	} else {
		lines.push(
			paint("  cannot identify the occupant on this machine (sandboxed netstat can't see it).", SGR.GRAY, color),
			`${paint("  ", SGR.GRAY, color)}${paint("brew install lsof", SGR.CYAN, color)}${paint("   # then rerun sshport for occupant detection", SGR.GRAY, color)}`,
		);
	}

	const retryPrefix = `  retrying in ${retryInSeconds}s — will switch to `;
	const retrySuffix = ` automatically once ${port} is free.`;
	lines.push(`${paint(retryPrefix, SGR.GRAY, color)}${paint("ACTIVE", SGR.BOLD_GREEN, color)}${paint(retrySuffix, SGR.GRAY, color)}`);

	return lines.join("\n");
}
