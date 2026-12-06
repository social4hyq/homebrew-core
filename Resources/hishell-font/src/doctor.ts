/**
 * Self-verification: after writing a conf.d rule, actually ask fontconfig to resolve
 * "HarmonyHeiTi" against hishell's real fonts.conf and confirm it lands on the font we just
 * installed — the same fc-match check that was originally done by hand. `install` runs this
 * once as a post-install sanity check; `doctor` runs the full set on demand.
 */
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { readInstalledFamily, readLastInstalledState, writeRule } from "./fcconfig.ts";
import type { HishellPaths } from "./paths.ts";
import type { CheckStatus } from "./theme.ts";

export interface DoctorCheck {
	status: CheckStatus;
	label: string;
	detail: string;
}

/**
 * Rewrites every `<cachedir>` entry (both the plain-absolute-path form and the
 * `<cachedir prefix="xdg">` form) in a fonts.conf's text to point at `scratchCacheDir`.
 *
 * Why this exists: hishell's fonts.conf declares *two* cachedir entries — one absolute path
 * under the app's own sandbox storage, one xdg-prefixed. Overriding only $XDG_CACHE_HOME (as
 * a first attempt at this did, by hand) leaves the absolute one in place; fontconfig writes
 * new cache files to the first *writable* declared cachedir, so verification runs still
 * created a stray, version-mismatched cache directory inside the app's real storage (brew's
 * fontconfig is 2.17/cache-10; the app's bundled one is older/cache-9 — confirmed harmless
 * but untidy when found by hand, and worth eliminating structurally rather than by
 * remembering to clean up after every verification run).
 */
export function neutralizeCachedirs(fontsConfXml: string, scratchCacheDir: string): string {
	return fontsConfXml.replace(/<cachedir(\s[^>]*)?>[^<]*<\/cachedir>/g, `<cachedir>${scratchCacheDir}</cachedir>`);
}

/** Runs `fc-match` for `pattern` against a scratch copy of `realFontsConfPath` (cachedirs neutralized into `scratchDir`) and returns the resolved family name, or undefined if fc-match produced no usable output. */
export async function fcMatchFamily(
	pattern: string,
	realFontsConfPath: string,
	scratchDir: string,
	fcMatchBin?: string,
): Promise<string | undefined> {
	await mkdir(scratchDir, { recursive: true });
	const real = await readFile(realFontsConfPath, "utf8");
	const scratchConfPath = join(scratchDir, "fonts.conf");
	const scratchCacheDir = join(scratchDir, "cache");
	await writeFile(scratchConfPath, neutralizeCachedirs(real, scratchCacheDir), "utf8");

	const bin = fcMatchBin ?? Bun.which("fc-match") ?? "fc-match";
	const proc = Bun.spawn([bin, "--format", "%{family}\n", pattern], {
		stdout: "pipe",
		stderr: "pipe",
		env: { ...process.env, FONTCONFIG_FILE: scratchConfPath },
	});
	const [out, code] = await Promise.all([new Response(proc.stdout).text(), proc.exited]);
	if (code !== 0) return undefined;
	const firstLine = out.split("\n").find((l) => l.trim().length > 0) ?? "";
	const family = firstLine.split(",")[0]?.trim();
	return family || undefined;
}

const REQUIRED_BINARIES = ["fc-match", "fc-scan", "tar", "xz"] as const;

export interface DoctorOptions {
	/** Scratch dir for the neutralized fonts.conf copy fc-match runs against — never the app's real fontconfig dir. */
	scratchDir: string;
	fcMatchBin?: string;
}

export async function runChecks(paths: HishellPaths, opts: DoctorOptions): Promise<DoctorCheck[]> {
	const checks: DoctorCheck[] = [];

	const sandboxOk = await Bun.file(paths.fontconfigFile).exists();
	checks.push({
		status: sandboxOk ? "ok" : "fail",
		label: "hishell sandbox",
		detail: sandboxOk ? paths.fontconfigFile : `not found at ${paths.fontconfigFile} — run this from a hishell terminal`,
	});
	if (!sandboxOk) return checks;

	for (const bin of REQUIRED_BINARIES) {
		const resolved = Bun.which(bin);
		checks.push({ status: resolved ? "ok" : "fail", label: bin, detail: resolved ?? "not found in PATH" });
	}

	const family = await readInstalledFamily(paths);
	checks.push({
		status: family ? "ok" : "skip",
		label: "conf.d rule",
		detail: family ? `targets "${family}"` : "nothing installed yet (run: hishell-font install <name>)",
	});
	if (!family) return checks;

	const matched = await fcMatchFamily("HarmonyHeiTi", paths.fontconfigFile, opts.scratchDir, opts.fcMatchBin);
	const matchOk = matched === family;
	checks.push({
		status: matchOk ? "ok" : "fail",
		label: "fc-match HarmonyHeiTi",
		detail: matchOk ? `→ ${matched}` : `expected "${family}", got "${matched ?? "(no match)"}" — try: hishell-font doctor --fix`,
	});

	const cjkMatched = await fcMatchFamily("HarmonyHeiTi:charset=4e2d", paths.fontconfigFile, opts.scratchDir, opts.fcMatchBin);
	const cjkOk = cjkMatched !== undefined && cjkMatched !== family;
	checks.push({
		status: cjkOk ? "ok" : "warn",
		label: "CJK fallback",
		detail: cjkOk
			? `→ ${cjkMatched}`
			: `Chinese text would render in "${cjkMatched ?? family}" — install a CJK-capable fallback font if this looks wrong`,
	});

	return checks;
}

export function allOk(checks: DoctorCheck[]): boolean {
	return checks.every((c) => c.status === "ok" || c.status === "skip");
}

export interface FixResult {
	fixed: boolean;
	family?: string;
}

/** Replays the conf.d rule from the last-installed state recorded outside the sandbox (see fcconfig.ts's writeLastInstalledState) — the fix for a hishell app upgrade having wiped conf.d out from under an existing install. */
export async function fix(paths: HishellPaths, cacheDir: string): Promise<FixResult> {
	const state = await readLastInstalledState(cacheDir);
	if (!state) return { fixed: false };
	await writeRule(paths, { family: state.family });
	return { fixed: true, family: state.family };
}
