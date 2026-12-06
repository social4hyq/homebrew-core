/**
 * Picks the right variant out of an extracted nerd-fonts archive, installs the ttf files,
 * and reads back each font's *real* family name — which is not derivable from the filename
 * or the font's marketing name, only from the font itself (fc-scan).
 *
 * Why "Mono" specifically: a terminal draws every glyph (including patched-in Nerd Font
 * icons) into a fixed-width cell. nerd-fonts ships up to three variants per family —
 * unsuffixed (icons keep their natural width), "Propo" (icons proportionally spaced), and
 * "Mono" (icons forced to exactly one or two cell-widths) — and only "Mono" keeps icon
 * glyphs aligned to the terminal's character grid. Many already-monospace source fonts
 * (Hack, JetBrainsMono, IBMPlexMono, ...) only need one variant and ship it unsuffixed —
 * findVariantTtfFiles falls back to that when a dedicated "Mono" build doesn't exist.
 */
import { copyFile, mkdir } from "node:fs/promises";
import { basename, join } from "node:path";

export type FontVariant = "mono" | "propo" | "default";

function isTtf(name: string): boolean {
	return name.toLowerCase().endsWith(".ttf");
}

/**
 * Filters `files` (basenames or paths — only the trailing component is inspected) down to
 * the requested variant. Returns an empty array (never throws) when nothing matches —
 * callers own the decision of whether that's fatal.
 */
export function findVariantTtfFiles(files: string[], variant: FontVariant): string[] {
	const ttfs = files.filter(isTtf);
	if (variant === "propo") {
		return ttfs.filter((f) => f.includes("NerdFontPropo"));
	}
	if (variant === "default") {
		return ttfs.filter((f) => f.includes("NerdFont") && !f.includes("NerdFontMono") && !f.includes("NerdFontPropo"));
	}
	// mono
	const mono = ttfs.filter((f) => f.includes("NerdFontMono"));
	if (mono.length > 0) return mono;
	// Font ships only one, already-monospace variant with no Mono/Propo split.
	return ttfs.filter((f) => f.includes("NerdFont") && !f.includes("NerdFontPropo"));
}

/** Picks the "Regular" weight out of a set of installed font file paths, for use as the representative file to run fc-scan against (its family name has no comma-separated weight alias — see fcconfig.ts's caller). */
export function pickRegularFile(files: string[]): string {
	const regular = files.find((f) => f.includes("-Regular."));
	if (regular) return regular;
	const first = files[0];
	if (!first) throw new Error("pickRegularFile: empty file list");
	return first;
}

export interface DetectFamilyOptions {
	/** Overrides the `fc-scan` binary used (tests, or pinning to a specific fontconfig install). Defaults to whatever `fc-scan` resolves to on PATH. */
	fcScanBin?: string;
}

/** Reads the font's true family name via `fc-scan`. fc-scan may print a comma-separated list of aliases for non-Regular weights (e.g. "FiraCode Nerd Font Mono,FiraCode Nerd Font Mono Med") — only the first (canonical) name is returned. */
export async function detectFamilyName(ttfPath: string, opts: DetectFamilyOptions = {}): Promise<string> {
	const bin = opts.fcScanBin ?? Bun.which("fc-scan") ?? "fc-scan";
	const proc = Bun.spawn([bin, "--format", "%{family}\n", ttfPath], { stdout: "pipe", stderr: "pipe" });
	const [out, code] = await Promise.all([new Response(proc.stdout).text(), proc.exited]);
	if (code !== 0) {
		const stderr = await new Response(proc.stderr).text();
		throw new Error(`fc-scan failed on ${ttfPath} (exit ${code}): ${stderr.trim()}`);
	}
	const firstLine = out.split("\n").find((l) => l.trim().length > 0) ?? "";
	const firstFamily = firstLine.split(",")[0]?.trim();
	if (!firstFamily) throw new Error(`fc-scan produced no family name for ${ttfPath} (output: ${JSON.stringify(out)})`);
	return firstFamily;
}

/** Copies each of `srcPaths` into `destDir` (created if missing) under its own basename; idempotent (re-copying the same source just overwrites with identical bytes). Throws if `srcPaths` is empty — that's a caller bug (findVariantTtfFiles already returned nothing, which should have been handled before reaching here) rather than a legitimate "install nothing" request. */
export async function installFontFiles(srcPaths: string[], destDir: string): Promise<string[]> {
	if (srcPaths.length === 0) {
		throw new Error("installFontFiles: no source font files given — nothing to install");
	}
	await mkdir(destDir, { recursive: true });
	const installed: string[] = [];
	for (const src of srcPaths) {
		const dest = join(destDir, basename(src));
		await copyFile(src, dest);
		installed.push(dest);
	}
	return installed;
}
