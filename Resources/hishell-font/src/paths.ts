/**
 * Path resolution and sandbox detection.
 *
 * hishell (com.huawei.hmos.hishell) is Alacritty's HarmonyOS port; its terminal core
 * (libalacritty_terminal.so) resolves fonts through a bundled fontconfig instance whose
 * config file lives at DEFAULT_ENTRY_FILES_DIR/fontconfig/fonts.conf. That path is inside
 * hishell's own app sandbox (uid-scoped hmdfs storage) — it is only visible to processes in
 * hishell's own process tree (a hishell terminal, or something spawned from one). Running
 * this tool over ssh, from a different terminal app, or as a different app's subprocess
 * will not see it, so every entry point must probe for it explicitly and fail with a
 * message that says so, instead of silently writing a rule nothing will ever read.
 */
import { mkdir, rm } from "node:fs/promises";
import { join } from "node:path";

export const DEFAULT_ENTRY_FILES_DIR = "/data/storage/el2/base/haps/entry/files";

/** Single rule file name — overwritten wholesale on every `install`, so exactly one font is ever "the" hishell-font-managed font at a time (multiple conf.d rule files stacking would fight each other for family precedence). */
export const RULE_FILE_NAME = "99-hishell-font.conf";

export interface HishellPaths {
	entryFilesDir: string;
	fontconfigDir: string;
	fontconfigFile: string;
	confDDir: string;
	ruleFile: string;
	/** Always-writable fallback font dir inside the app sandbox itself (owned by our own uid), used when ~/.local/share/fonts isn't writable. */
	sandboxFontDir: string;
}

export function hishellPaths(entryFilesDir: string = DEFAULT_ENTRY_FILES_DIR): HishellPaths {
	const fontconfigDir = join(entryFilesDir, "fontconfig");
	const confDDir = join(fontconfigDir, "conf.d");
	return {
		entryFilesDir,
		fontconfigDir,
		fontconfigFile: join(fontconfigDir, "fonts.conf"),
		confDDir,
		ruleFile: join(confDDir, RULE_FILE_NAME),
		sandboxFontDir: join(entryFilesDir, "fonts"),
	};
}

export class SandboxNotFoundError extends Error {
	override readonly name = "SandboxNotFoundError";
}

/** Confirms hishell's own fontconfig is visible from here; throws SandboxNotFoundError with an actionable message otherwise. Every command that touches the filesystem should call this first. */
export async function assertSandbox(paths: HishellPaths): Promise<void> {
	if (await Bun.file(paths.fontconfigFile).exists()) return;
	throw new SandboxNotFoundError(
		`hishell's fontconfig was not found at ${paths.fontconfigFile}.\n` +
			"hishell-font must run inside hishell's own app sandbox — that path is only visible\n" +
			"to the com.huawei.hmos.hishell process tree. Run it from a hishell terminal window\n" +
			"(not over ssh, and not from a different terminal app).",
	);
}

/** Builds the default (dir, fallback) probe order: user-level ~/.local/share/fonts first (survives a hishell app upgrade/reinstall), the app sandbox's own fonts dir second (always writable — it's owned by our own uid, per paths.ts's sandboxFontDir). */
export function defaultFontInstallCandidates(homeDir: string, paths: HishellPaths): string[] {
	return [join(homeDir, ".local", "share", "fonts"), paths.sandboxFontDir];
}

/**
 * Returns the first candidate directory that is actually writable, creating it (and any
 * missing parents) as needed. Probes with mkdir + a real write-then-delete rather than
 * trusting `stat` permission bits — this machine's hmdfs mounts have shown permission bits
 * that don't reflect actual writability (see paths.test.ts), so the only trustworthy signal
 * is attempting the real operation.
 */
export async function resolveFontInstallDir(candidates: string[]): Promise<string> {
	for (const dir of candidates) {
		try {
			await mkdir(dir, { recursive: true });
			const probe = join(dir, `.hishell-font-write-probe-${process.pid}`);
			await Bun.write(probe, "");
			await rm(probe);
			return dir;
		} catch {
			continue;
		}
	}
	throw new Error(`none of the candidate font directories are writable: ${candidates.join(", ")}`);
}
