/**
 * Argument parsing, kept as pure functions separate from cli.ts's I/O so the parsing rules
 * (and their error messages) are unit-testable without touching the network or filesystem.
 */
import type { FontVariant } from "./fontinstall.ts";
import { DEFAULT_RELEASE_TAG } from "./release.ts";

export type Command = "list" | "install" | "uninstall" | "status" | "doctor" | "help" | "version";

const SUBCOMMANDS: readonly Command[] = ["list", "install", "uninstall", "status", "doctor"];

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

export interface InstallFlags {
	name: string;
	release: string;
	variant: FontVariant;
	configure: boolean;
}

const VARIANTS: readonly FontVariant[] = ["mono", "propo", "default"];

/** Parses the args following `hishell-font install` (i.e. argv[1:]). */
export function parseInstallFlags(args: string[]): InstallFlags {
	let name: string | undefined;
	let release: string = DEFAULT_RELEASE_TAG;
	let variant: FontVariant = "mono";
	let configure = true;

	for (let i = 0; i < args.length; i++) {
		const arg = args[i] ?? "";
		if (!arg.startsWith("--")) {
			if (name !== undefined) throw new Error(`unexpected extra positional argument "${arg}"`);
			name = arg;
			continue;
		}
		switch (arg) {
			case "--release": {
				const v = args[++i];
				if (!v) throw new Error("--release requires a tag, e.g. v3.5.0");
				release = v;
				break;
			}
			case "--variant": {
				const v = args[++i];
				if (!v || !(VARIANTS as readonly string[]).includes(v)) {
					throw new Error(`--variant must be one of: ${VARIANTS.join(", ")} (got "${v}")`);
				}
				variant = v as FontVariant;
				break;
			}
			case "--no-configure":
				configure = false;
				break;
			default:
				throw new Error(`unrecognized flag "${arg}"`);
		}
	}

	if (!name) throw new Error("hishell-font install: missing required <font-name> argument (see: hishell-font list)");

	return { name, release, variant, configure };
}

export interface UninstallFlags {
	name: string;
}

/** Parses the args following `hishell-font uninstall` (i.e. argv[1:]). */
export function parseUninstallFlags(args: string[]): UninstallFlags {
	const name = args[0];
	if (!name) throw new Error("hishell-font uninstall: missing required <font-name> argument");
	if (args.length > 1) throw new Error(`unexpected extra positional argument "${args[1]}"`);
	return { name };
}

export interface DoctorFlags {
	fix: boolean;
}

/** Parses the args following `hishell-font doctor` (i.e. argv[1:]). */
export function parseDoctorFlags(args: string[]): DoctorFlags {
	let fix = false;
	for (const arg of args) {
		if (arg === "--fix") {
			fix = true;
			continue;
		}
		throw new Error(`unrecognized flag "${arg}"`);
	}
	return { fix };
}
