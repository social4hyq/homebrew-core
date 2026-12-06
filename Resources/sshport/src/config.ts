/**
 * ~/.config/sshport/config.json — per-host overrides on top of
 * DEFAULT_HOST_CONFIG. Validation is deliberately strict: a malformed config
 * fails loudly at startup rather than silently falling back to defaults the
 * user didn't ask for.
 */
import { mkdir, rename, unlink } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { DEFAULT_HOST_CONFIG, type HostConfig, type SshportConfig } from "./types.ts";

/** Default location: $XDG_CONFIG_HOME/sshport/config.json, falling back to ~/.config/sshport/config.json. */
export function defaultConfigPath(): string {
	const base = process.env.XDG_CONFIG_HOME || join(homedir(), ".config");
	return join(base, "sshport", "config.json");
}

function isPlainObject(v: unknown): v is Record<string, unknown> {
	return typeof v === "object" && v !== null && !Array.isArray(v);
}

function assertPortArray(name: string, v: unknown): asserts v is number[] {
	if (!Array.isArray(v) || !v.every((n) => Number.isInteger(n) && n >= 0 && n <= 65535)) {
		throw new Error(`sshport config: "${name}" must be an array of ports (0-65535), got ${JSON.stringify(v)}`);
	}
}

function parseHostConfig(host: string, raw: Record<string, unknown>): Partial<HostConfig> {
	const out: Partial<HostConfig> = {};

	if ("portRange" in raw) {
		const pr = raw.portRange;
		if (
			!Array.isArray(pr) ||
			pr.length !== 2 ||
			!pr.every((n) => Number.isInteger(n) && n >= 1 && n <= 65535)
		) {
			throw new Error(`sshport config [${host}]: "portRange" must be [min,max] with 1<=min<=max<=65535`);
		}
		const [min, max] = pr as [number, number];
		if (min > max) {
			throw new Error(`sshport config [${host}]: "portRange" min (${min}) must be <= max (${max})`);
		}
		out.portRange = [min, max];
	}

	if ("exclude" in raw) {
		assertPortArray("exclude", raw.exclude);
		out.exclude = raw.exclude as number[];
	}
	if ("include" in raw) {
		assertPortArray("include", raw.include);
		out.include = raw.include as number[];
	}

	if ("interval" in raw) {
		if (typeof raw.interval !== "number" || raw.interval <= 0) {
			throw new Error(`sshport config [${host}]: "interval" must be a positive number of ms, got ${JSON.stringify(raw.interval)}`);
		}
		out.interval = raw.interval;
	}

	if ("maxTunnels" in raw) {
		if (typeof raw.maxTunnels !== "number" || raw.maxTunnels <= 0) {
			throw new Error(`sshport config [${host}]: "maxTunnels" must be a positive number, got ${JSON.stringify(raw.maxTunnels)}`);
		}
		out.maxTunnels = raw.maxTunnels;
	}

	if ("ownerOnly" in raw) {
		if (typeof raw.ownerOnly !== "boolean") {
			throw new Error(`sshport config [${host}]: "ownerOnly" must be a boolean`);
		}
		out.ownerOnly = raw.ownerOnly;
	}

	if ("bindAddr" in raw) {
		if (typeof raw.bindAddr !== "string" || raw.bindAddr.length === 0) {
			throw new Error(`sshport config [${host}]: "bindAddr" must be a non-empty string`);
		}
		out.bindAddr = raw.bindAddr;
	}

	if ("sshPort" in raw) {
		if (!Number.isInteger(raw.sshPort) || (raw.sshPort as number) < 1 || (raw.sshPort as number) > 65535) {
			throw new Error(`sshport config [${host}]: "sshPort" must be an integer 1-65535, got ${JSON.stringify(raw.sshPort)}`);
		}
		out.sshPort = raw.sshPort as number;
	}

	return out;
}

/** Validates and normalizes raw JSON into an SshportConfig. Throws with a descriptive message on any malformed field. */
export function parseConfig(raw: unknown): SshportConfig {
	if (raw === undefined || raw === null) return { hosts: {} };
	if (!isPlainObject(raw)) {
		throw new Error(`sshport config: expected a JSON object at the top level, got ${JSON.stringify(raw)}`);
	}
	if (!("hosts" in raw)) return { hosts: {} };
	if (!isPlainObject(raw.hosts)) {
		throw new Error('sshport config: "hosts" must be an object keyed by "[user@]host"');
	}
	const hosts: Record<string, Partial<HostConfig>> = {};
	for (const [host, hostRaw] of Object.entries(raw.hosts)) {
		if (!isPlainObject(hostRaw)) {
			throw new Error(`sshport config [${host}]: expected an object, got ${JSON.stringify(hostRaw)}`);
		}
		hosts[host] = parseHostConfig(host, hostRaw);
	}
	return { hosts };
}

/** Merges DEFAULT_HOST_CONFIG with the (possibly absent/partial) per-host override. */
export function getHostConfig(config: SshportConfig, host: string): HostConfig {
	return { ...DEFAULT_HOST_CONFIG, ...config.hosts[host] };
}

/** Reads and validates config.json. A missing file is not an error — returns the empty default. */
export async function loadConfig(path: string): Promise<SshportConfig> {
	const file = Bun.file(path);
	if (!(await file.exists())) return { hosts: {} };
	let raw: unknown;
	try {
		raw = await file.json();
	} catch (err) {
		throw new Error(`sshport config: ${path} is not valid JSON: ${(err as Error).message}`);
	}
	return parseConfig(raw);
}

let saveConfigCounter = 0;

/** Writes config.json atomically (tmp file + rename in the same directory) so a crash mid-write never leaves a truncated file. */
export async function saveConfig(path: string, config: SshportConfig): Promise<void> {
	const dir = dirname(path);
	await mkdir(dir, { recursive: true });
	// Per-call unique suffix (pid+counter), not just a hash of the path — see the identical
	// fix/rationale in statestore.ts's atomicWrite, found via a real race against 172.16.105.2.
	const tmpPath = join(dir, `.${Bun.hash(path).toString(36)}.${process.pid}.${saveConfigCounter++}.tmp`);
	await Bun.write(tmpPath, `${JSON.stringify(config, null, "\t")}\n`);
	try {
		await rename(tmpPath, path);
	} catch (err) {
		await unlink(tmpPath).catch(() => {});
		throw err;
	}
}
