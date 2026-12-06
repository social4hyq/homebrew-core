/**
 * Generates and manages the fontconfig conf.d rule that makes hishell actually use an
 * installed Nerd Font. This template was hand-verified against hishell's real fonts.conf
 * with `fc-match` before being folded into this tool (see the project's originating plan):
 * `HarmonyHeiTi` (the family hishell's toml config requests — that toml field is otherwise
 * dead: hishell's ArkTS side parses it with a `family\s*=\s*"(\d+)"` regex that only ever
 * matches digits, never a real font name, so fontconfig substitution is the only lever that
 * actually works) gets the target family prepended with strong binding, HarmonyOS Sans SC
 * appended with weak binding so CJK still renders (Nerd Fonts carry no CJK glyphs), and the
 * generic "monospace" alias points at the same family.
 */
import { mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { HishellPaths } from "./paths.ts";

const DEFAULT_CJK_FALLBACK = "HarmonyOS Sans SC";

export interface RuleOptions {
	family: string;
	cjkFallback?: string;
}

function escapeXml(s: string): string {
	return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&apos;");
}

/** The XML spec forbids a literal "--" anywhere inside a comment body (only "-->" may close one) — collapsing any run of 2+ hyphens to a single em dash keeps arbitrary text (already run through escapeXml, for the "<"/">"/quote handling comments and `<string>` content share) safe to interpolate into the `<!-- -->` block below. Caught for real: a family name never triggered this, but the template's own prose ("doctor --fix") did, and broke fontconfig's XML parser (see doctor.test.ts). */
function sanitizeComment(s: string): string {
	return s.replace(/-{2,}/g, "—");
}

export function renderRule(opts: RuleOptions): string {
	const family = escapeXml(opts.family);
	const cjk = escapeXml(opts.cjkFallback ?? DEFAULT_CJK_FALLBACK);
	const familyComment = sanitizeComment(family);
	const cjkComment = sanitizeComment(cjk);
	return `<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<!--
  Managed by hishell-font - do not hand-edit, it is overwritten wholesale on every
  "hishell-font install" / "doctor fix" run.

  Routes hishell's requested family "HarmonyHeiTi" (and the generic "monospace" alias) to
  ${familyComment}, so this font's glyphs (including any Nerd Font icons) render instead of
  falling back to hishell's default. CJK still falls back to ${cjkComment}, since Nerd Fonts
  carry no CJK glyphs. This fontconfig instance is only consumed by hishell's own terminal
  core (libalacritty_terminal.so): it does not affect system UI or other apps.
-->
<fontconfig>

	<match target="pattern">
		<test qual="any" name="family">
			<string>HarmonyHeiTi</string>
		</test>
		<edit name="family" mode="prepend" binding="strong">
			<string>${family}</string>
		</edit>
	</match>

	<match target="pattern">
		<test qual="any" name="family">
			<string>HarmonyHeiTi</string>
		</test>
		<edit name="family" mode="append" binding="weak">
			<string>${cjk}</string>
		</edit>
	</match>

	<alias binding="strong">
		<family>monospace</family>
		<prefer>
			<family>${family}</family>
		</prefer>
	</alias>

</fontconfig>
`;
}

/** Writes the rule file, creating conf.d if needed. Overwrites in place — there is deliberately never more than one hishell-font-managed rule file at a time (see paths.ts's RULE_FILE_NAME doc comment: multiple rule files would fight over family precedence). */
export async function writeRule(paths: HishellPaths, opts: RuleOptions): Promise<void> {
	await mkdir(paths.confDDir, { recursive: true });
	await writeFile(paths.ruleFile, renderRule(opts), "utf8");
}

/** Removes the rule file if present. Returns whether it existed (never throws for "already gone"). */
export async function removeRule(paths: HishellPaths): Promise<boolean> {
	const existed = await Bun.file(paths.ruleFile).exists();
	if (existed) await rm(paths.ruleFile);
	return existed;
}

/** Best-effort read of the family name the current rule file targets — for `status`/`doctor` reporting, not for anything fontconfig itself parses. Returns undefined if there is no rule file, or its contents don't look like something writeRule produced (e.g. hand-edited). */
export async function readInstalledFamily(paths: HishellPaths): Promise<string | undefined> {
	let contents: string;
	try {
		contents = await readFile(paths.ruleFile, "utf8");
	} catch {
		return undefined;
	}
	const m = /mode="prepend" binding="strong">\s*<string>(.*?)<\/string>/s.exec(contents);
	if (!m?.[1]) return undefined;
	return m[1].replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, "&");
}

export interface LastInstalled {
	family: string;
}

/**
 * Records which family `install` last configured, in `cacheDir` — deliberately *outside*
 * hishell's own app-sandbox storage (paths.ts's entryFilesDir), because that whole tree gets
 * reset on a hishell app upgrade/reinstall (conf.d included). `doctor --fix` reads this back
 * to replay the rule file when the sandbox's conf.d has been wiped but the actual font files
 * (installed to ~/.local/share/fonts, also outside the sandbox — see paths.ts) still exist.
 */
export async function writeLastInstalledState(cacheDir: string, family: string): Promise<void> {
	await mkdir(cacheDir, { recursive: true });
	await writeFile(join(cacheDir, "last-install.json"), JSON.stringify({ family } satisfies LastInstalled), "utf8");
}

export async function readLastInstalledState(cacheDir: string): Promise<LastInstalled | undefined> {
	try {
		const raw = await readFile(join(cacheDir, "last-install.json"), "utf8");
		const parsed = JSON.parse(raw) as { family?: unknown };
		if (typeof parsed.family === "string") return { family: parsed.family };
		return undefined;
	} catch {
		return undefined;
	}
}
