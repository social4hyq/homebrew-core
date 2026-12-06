/**
 * Argument parsing, kept as pure functions separate from cli.ts's I/O so
 * the parsing rules (and their error messages) are unit-testable without
 * touching the network, filesystem, or process lifecycle.
 */

export type Command = "up" | "status" | "stop" | "setup" | "doctor" | "help" | "version";

const SUBCOMMANDS: readonly Command[] = ["up", "status", "stop", "setup", "doctor"];

export interface ParsedArgv {
	command: Command;
	rest: string[];
}

export function parseArgv(argv: string[]): ParsedArgv {
	if (argv.length === 0) return { command: "help", rest: [] };
	const [first, ...rest] = argv;
	if (first === "--version" || first === "-v") return { command: "version", rest };
	if (first === "--help" || first === "-h") return { command: "help", rest };
	if ((SUBCOMMANDS as readonly string[]).includes(first ?? "")) {
		return { command: first as Command, rest };
	}
	throw new Error(`unknown command "${first}" (expected one of: ${SUBCOMMANDS.join(", ")})`);
}

export interface UpFlags {
	host: string;
	daemon: boolean;
	interval?: number;
	ports?: [number, number];
	exclude?: number[];
	bind?: string;
	/** ssh -p target for reaching `host`; undefined lets ssh/ssh_config decide (usually 22). */
	port?: number;
	/** Internal: set by the detached child process re-exec that --daemon spawns, so it knows to run the real event loop instead of forking again. */
	foreground: boolean;
}

function parseSshPort(flagName: string, v: string | undefined): number {
	const n = Number(v);
	if (!v || !Number.isInteger(n) || n < 1 || n > 65535) {
		throw new Error(`${flagName} requires an integer 1-65535, got "${v}"`);
	}
	return n;
}

function parsePortRange(spec: string): [number, number] {
	const m = /^(\d+)-(\d+)$/.exec(spec);
	if (!m) throw new Error(`--ports must look like "MIN-MAX", got "${spec}"`);
	const min = Number(m[1]);
	const max = Number(m[2]);
	if (min < 1 || max > 65535 || min > max) {
		throw new Error(`--ports "${spec}" must satisfy 1 <= MIN <= MAX <= 65535`);
	}
	return [min, max];
}

function parsePortList(spec: string): number[] {
	return spec.split(",").map((s) => {
		const n = Number(s.trim());
		if (!Number.isInteger(n) || n < 0 || n > 65535) {
			throw new Error(`invalid port "${s}" in "${spec}"`);
		}
		return n;
	});
}

/** Parses the args following `sshport up` (i.e. argv[1:]). */
export function parseUpFlags(args: string[]): UpFlags {
	let host: string | undefined;
	let daemon = false;
	let interval: number | undefined;
	let ports: [number, number] | undefined;
	let exclude: number[] | undefined;
	let bind: string | undefined;
	let port: number | undefined;
	let foreground = false;

	for (let i = 0; i < args.length; i++) {
		const arg = args[i] ?? "";
		if (!arg.startsWith("--")) {
			if (host !== undefined) throw new Error(`unexpected extra positional argument "${arg}"`);
			host = arg;
			continue;
		}
		switch (arg) {
			case "--daemon":
				daemon = true;
				break;
			case "--foreground":
				foreground = true;
				break;
			case "--interval": {
				const v = args[++i];
				const n = Number(v);
				if (!v || Number.isNaN(n) || n <= 0) throw new Error(`--interval requires a positive number of ms, got "${v}"`);
				interval = n;
				break;
			}
			case "--ports": {
				const v = args[++i];
				if (!v) throw new Error("--ports requires a value like 3000-9000");
				ports = parsePortRange(v);
				break;
			}
			case "--exclude": {
				const v = args[++i];
				if (!v) throw new Error("--exclude requires a comma-separated port list");
				exclude = parsePortList(v);
				break;
			}
			case "--bind": {
				const v = args[++i];
				if (!v) throw new Error("--bind requires an address, e.g. 0.0.0.0");
				bind = v;
				break;
			}
			case "--port":
				port = parseSshPort("--port", args[++i]);
				break;
			default:
				throw new Error(`unrecognized flag "${arg}"`);
		}
	}

	if (!host) throw new Error("sshport up: missing required [user@]host argument");

	return { host, daemon, interval, ports, exclude, bind, port, foreground };
}

export interface StatusFlags {
	host: string;
	watch: boolean;
	/** Poll interval in ms, only meaningful with --watch. */
	interval?: number;
}

/** Parses the args following `sshport status` (i.e. argv[1:]). */
export function parseStatusFlags(args: string[]): StatusFlags {
	let host: string | undefined;
	let watch = false;
	let interval: number | undefined;

	for (let i = 0; i < args.length; i++) {
		const arg = args[i] ?? "";
		if (!arg.startsWith("--")) {
			if (host !== undefined) throw new Error(`unexpected extra positional argument "${arg}"`);
			host = arg;
			continue;
		}
		switch (arg) {
			case "--watch":
				watch = true;
				break;
			case "--interval": {
				const v = args[++i];
				const n = Number(v);
				if (!v || Number.isNaN(n) || n <= 0) throw new Error(`--interval requires a positive number of ms, got "${v}"`);
				interval = n;
				break;
			}
			default:
				throw new Error(`unrecognized flag "${arg}"`);
		}
	}

	if (!host) throw new Error("sshport status: missing required [user@]host argument");

	return { host, watch, interval };
}

export interface SetupFlags {
	host: string;
	/** ssh -p target for reaching `host`; undefined lets ssh/ssh_config decide (usually 22). */
	port?: number;
}

/** Parses the args following `sshport setup` (i.e. argv[1:]). */
export function parseSetupFlags(args: string[]): SetupFlags {
	let host: string | undefined;
	let port: number | undefined;

	for (let i = 0; i < args.length; i++) {
		const arg = args[i] ?? "";
		if (!arg.startsWith("--")) {
			if (host !== undefined) throw new Error(`unexpected extra positional argument "${arg}"`);
			host = arg;
			continue;
		}
		switch (arg) {
			case "--port":
				port = parseSshPort("--port", args[++i]);
				break;
			default:
				throw new Error(`unrecognized flag "${arg}"`);
		}
	}

	if (!host) throw new Error("sshport setup: missing required [user@]host argument");

	return { host, port };
}
