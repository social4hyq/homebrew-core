/**
 * Passwordless auth bootstrap. sshport never reads, stores, or forwards the
 * user's SSH password — it's typed once, directly to `ssh`'s own password
 * prompt (which talks to /dev/tty, not our stdin/stdout), while we use a
 * dedicated ed25519 keypair for every subsequent connection.
 *
 * Key facts this design leans on (see plan §1, verified in exploration):
 *   - ssh's password/keyboard-interactive prompt reads from the controlling
 *     terminal directly, so our stdin is free to carry the public key text
 *     during the install step.
 *   - StrictHostKeyChecking=accept-new (never "no") — first contact is
 *     trusted automatically and ssh prints the fingerprint to stderr, which
 *     we inherit rather than swallow, so the user actually sees it.
 */
import { chmod } from "node:fs/promises";

export function sshBaseArgs(opts: { keyPath: string; port?: number }): string[] {
	return [
		...(opts.port !== undefined ? ["-p", String(opts.port)] : []),
		"-i",
		opts.keyPath,
		"-o",
		"IdentitiesOnly=yes",
		"-o",
		"StrictHostKeyChecking=accept-new",
	];
}

export function buildProbeArgs(host: string, keyPath: string, port?: number): string[] {
	return [...sshBaseArgs({ keyPath, port }), "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host, "true"];
}

// Idempotent (grep -qxF before appending) so re-running setup never duplicates the key.
// Password prompt happens implicitly during the ssh handshake, before this script runs.
const INSTALL_SCRIPT = [
	"umask 077",
	"mkdir -p ~/.ssh",
	'K=$(cat)',
	'grep -qxF "$K" ~/.ssh/authorized_keys 2>/dev/null || echo "$K" >> ~/.ssh/authorized_keys',
	"chmod 700 ~/.ssh",
	"chmod 600 ~/.ssh/authorized_keys",
].join("; ");

export function buildInstallArgs(host: string, port?: number): string[] {
	return [
		...(port !== undefined ? ["-p", String(port)] : []),
		"-o",
		"PubkeyAuthentication=no",
		"-o",
		"PreferredAuthentications=password,keyboard-interactive",
		"-o",
		"StrictHostKeyChecking=accept-new",
		host,
		INSTALL_SCRIPT,
	];
}

export function buildKeygenArgs(keyPath: string): string[] {
	return ["-t", "ed25519", "-N", "", "-f", keyPath, "-C", "sshport", "-q"];
}

interface RunResult {
	code: number;
	stdout: string;
	stderr: string;
}

async function run(cmd: string, args: string[]): Promise<RunResult> {
	const proc = Bun.spawn([cmd, ...args], { stdin: "ignore", stdout: "pipe", stderr: "pipe" });
	const [stdout, stderr, code] = await Promise.all([
		new Response(proc.stdout).text(),
		new Response(proc.stderr).text(),
		proc.exited,
	]);
	return { code, stdout, stderr };
}

/**
 * BatchMode probe — never blocks on a prompt. rc===0 means the keypair
 * already authenticates.
 *
 * Must check the key file exists *before* invoking ssh: verified against
 * 172.16.105.2 that `ssh -i <missing-path> -o IdentitiesOnly=yes` does NOT
 * fail closed — OpenSSH treats an inaccessible -i target as if it was never
 * specified and silently falls back to the user's default identities
 * (~/.ssh/id_ed25519 etc). On a machine where those already authenticate
 * passwordless, that made this probe report "already authenticated" even
 * though the dedicated sshport key had never been generated — defeating the
 * whole point of using an isolated key. (IdentitiesOnly correctly restricts
 * to *only* the given key when that key file exists but isn't authorized —
 * this fallback is specific to the file being missing.)
 */
export async function probeAuth(host: string, keyPath: string, port?: number): Promise<boolean> {
	if (!(await Bun.file(keyPath).exists())) return false;
	const { code } = await run("ssh", buildProbeArgs(host, keyPath, port));
	return code === 0;
}

/**
 * Generates a dedicated ed25519 keypair (empty passphrase — this key exists
 * solely so sshport can reconnect unattended) if one doesn't already exist
 * at keyPath. No-op otherwise; never regenerates an existing key.
 */
export async function ensureKeypair(keyPath: string): Promise<{ created: boolean }> {
	if (await Bun.file(keyPath).exists()) return { created: false };
	const { code, stderr } = await run("ssh-keygen", buildKeygenArgs(keyPath));
	if (code !== 0) {
		throw new Error(`sshport: ssh-keygen failed for ${keyPath}: ${stderr.trim()}`);
	}
	await chmod(keyPath, 0o600);
	return { created: true };
}

/**
 * Installs the public key via password/keyboard-interactive auth. stdin
 * carries the pubkey text (piped); stdout/stderr are inherited so the user
 * sees ssh's own password prompt and host-key fingerprint live.
 */
export async function installPublicKey(host: string, pubKeyPath: string, port?: number): Promise<void> {
	const pubkey = await Bun.file(pubKeyPath).text();
	const proc = Bun.spawn(["ssh", ...buildInstallArgs(host, port)], {
		stdin: "pipe",
		stdout: "inherit",
		stderr: "inherit",
	});
	proc.stdin.write(pubkey);
	await proc.stdin.end();
	const code = await proc.exited;
	if (code !== 0) {
		throw new Error(`sshport: failed to install public key on ${host} (ssh exited ${code})`);
	}
}

export interface SetupAuthDeps {
	probe: (host: string, keyPath: string, port?: number) => Promise<boolean>;
	ensureKeypair: (keyPath: string) => Promise<{ created: boolean }>;
	installPublicKey: (host: string, pubKeyPath: string, port?: number) => Promise<void>;
}

const defaultDeps: SetupAuthDeps = { probe: probeAuth, ensureKeypair, installPublicKey };

export interface SetupAuthResult {
	alreadyAuthenticated: boolean;
	keyCreated: boolean;
}

/**
 * Orchestrates the full bootstrap: fast-path if the key already works,
 * otherwise generate+install+re-verify. Dependencies are injectable so this
 * control flow is unit-testable without a real network/tty.
 */
export async function setupAuth(
	host: string,
	keyPath: string,
	deps: Partial<SetupAuthDeps> = {},
	port?: number,
): Promise<SetupAuthResult> {
	const d: SetupAuthDeps = { ...defaultDeps, ...deps };

	if (await d.probe(host, keyPath, port)) {
		return { alreadyAuthenticated: true, keyCreated: false };
	}

	const { created } = await d.ensureKeypair(keyPath);
	await d.installPublicKey(host, `${keyPath}.pub`, port);

	if (!(await d.probe(host, keyPath, port))) {
		const pubkey = await Bun.file(`${keyPath}.pub`)
			.text()
			.catch(() => "");
		throw new Error(
			[
				`sshport: could not establish password-less auth to ${host}.`,
				"The server may have password authentication disabled. Install this public key manually:",
				`  ${keyPath}.pub`,
				pubkey,
			]
				.filter(Boolean)
				.join("\n"),
		);
	}

	return { alreadyAuthenticated: false, keyCreated: created };
}
