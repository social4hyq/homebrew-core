#!/usr/bin/env bun
/**
 * hishell-font — composition root. Wires paths/release/download/fontinstall/fcconfig/doctor
 * together into the `list`/`install`/`uninstall`/`status`/`doctor` subcommands. Argument
 * parsing itself lives in cli-args.ts (unit tested); everything here is I/O orchestration.
 */
import { readdir, rm } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import {
	type DoctorFlags,
	type InstallFlags,
	type ParsedArgv,
	type UninstallFlags,
	parseArgv,
	parseDoctorFlags,
	parseInstallFlags,
	parseUninstallFlags,
} from "./cli-args.ts";
import { downloadVerified, extractTarXz } from "./download.ts";
import { allOk, fix as doctorFix, runChecks } from "./doctor.ts";
import { readInstalledFamily, readLastInstalledState, removeRule, writeLastInstalledState, writeRule } from "./fcconfig.ts";
import { detectFamilyName, findVariantTtfFiles, installFontFiles, pickRegularFile } from "./fontinstall.ts";
import { defaultFontInstallCandidates, hishellPaths, resolveFontInstallDir, SandboxNotFoundError, assertSandbox } from "./paths.ts";
import { DEFAULT_RELEASE_TAG, fetchReleaseInfo, findAsset, listFontNames } from "./release.ts";
import { checkLine, createStyler, ICON } from "./theme.ts";
import pkg from "../package.json" with { type: "json" };

function defaultCacheDir(): string {
	const base = process.env.XDG_CACHE_HOME || join(homedir(), ".cache");
	return join(base, "hishell-font");
}

function streamColor(stream: { isTTY?: boolean }): boolean {
	return (stream.isTTY ?? false) && !process.env.NO_COLOR;
}

function printHelp(): void {
	console.log(`hishell-font ${pkg.version} — install a Nerd Font (nerd-fonts.com) for hishell,
HarmonyOS's Alacritty-based terminal, which has no font-picker UI and only resolves fonts
through fontconfig.

Usage:
  hishell-font list                        list installable font families
  hishell-font install <name> [--release TAG] [--variant mono|propo|default] [--no-configure]
  hishell-font uninstall <name>
  hishell-font status                      show what's currently configured
  hishell-font doctor [--fix]              verify the setup, or repair it
  hishell-font --version | --help

Restart hishell after install/uninstall/doctor --fix for the change to take effect.
`);
}

async function listExtractedTtfFiles(extractDir: string): Promise<string[]> {
	const entries = await readdir(extractDir, { recursive: true });
	return entries.filter((e) => e.toLowerCase().endsWith(".ttf")).map((e) => join(extractDir, e));
}

async function cmdList(): Promise<void> {
	const release = await fetchReleaseInfo(process.env.HISHELL_FONT_RELEASE || DEFAULT_RELEASE_TAG, {
		cacheDir: defaultCacheDir(),
	});
	for (const name of listFontNames(release)) console.log(name);
}

async function cmdInstall(flags: InstallFlags): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	const paths = hishellPaths();
	await assertSandbox(paths);

	const cacheDir = defaultCacheDir();
	console.log(`${s.brand("hishell-font")}: looking up "${s.strong(flags.name)}" in nerd-fonts ${flags.release}...`);
	const release = await fetchReleaseInfo(flags.release, { cacheDir });
	const asset = findAsset(release, flags.name);
	if (!asset) {
		throw new Error(`"${flags.name}" is not a known nerd-fonts family for release ${flags.release}. Run: hishell-font list`);
	}

	const archivePath = join(cacheDir, "downloads", `${asset.name}-${release.tag}.tar.xz`);
	console.log(`${s.dim(`downloading ${asset.url} (${(asset.size / 1024 / 1024).toFixed(1)} MB)...`)}`);
	await downloadVerified(asset, archivePath, {});
	console.log(`${s.ok(ICON.OK)} checksum verified`);

	const extractDir = join(cacheDir, "extract", `${asset.name}-${release.tag}`);
	await extractTarXz(archivePath, extractDir);

	const allTtfPaths = await listExtractedTtfFiles(extractDir);
	const allTtfBasenames = allTtfPaths.map((p) => p.slice(extractDir.length + 1));
	const variantBasenames = findVariantTtfFiles(allTtfBasenames, flags.variant);
	if (variantBasenames.length === 0) {
		const found = allTtfBasenames.length > 0 ? allTtfBasenames.join(", ") : "(no .ttf files at all)";
		throw new Error(`no "${flags.variant}" variant found for "${asset.name}". Files in the archive: ${found}`);
	}
	const variantPaths = variantBasenames.map((b) => join(extractDir, b));

	const installDir = await resolveFontInstallDir(defaultFontInstallCandidates(homedir(), paths));
	const installed = await installFontFiles(variantPaths, installDir);
	console.log(`${s.ok(ICON.OK)} installed ${installed.length} file(s) to ${s.dim(installDir)}`);

	const family = await detectFamilyName(pickRegularFile(installed));
	console.log(`${s.ok(ICON.OK)} font family: ${s.strong(family)}`);

	if (!flags.configure) {
		console.log(s.dim(`${ICON.SKIP} --no-configure: skipped writing the fontconfig rule`));
		return;
	}

	await writeRule(paths, { family });
	await writeLastInstalledState(cacheDir, family);
	console.log(`${s.ok(ICON.OK)} wrote fontconfig rule: HarmonyHeiTi → ${family}`);

	const checks = await runChecks(paths, { scratchDir: join(cacheDir, "verify-scratch") });
	const matchCheck = checks.find((c) => c.label === "fc-match HarmonyHeiTi");
	if (matchCheck) console.log(checkLine(matchCheck.status, matchCheck.label, matchCheck.detail, s));

	console.log(`\n${s.info("Restart hishell for the new font to take effect.")}`);
}

async function cmdUninstall(flags: UninstallFlags): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	const paths = hishellPaths();
	await assertSandbox(paths);

	const needle = flags.name.toLowerCase();
	const candidateDirs = defaultFontInstallCandidates(homedir(), paths);
	let removedFiles = 0;
	for (const dir of candidateDirs) {
		let entries: string[];
		try {
			entries = await readdir(dir);
		} catch {
			continue;
		}
		for (const entry of entries) {
			if (!entry.toLowerCase().endsWith(".ttf")) continue;
			if (!entry.toLowerCase().startsWith(needle)) continue;
			await rm(join(dir, entry));
			removedFiles++;
			console.log(`${s.ok(ICON.OK)} removed ${join(dir, entry)}`);
		}
	}

	const currentFamily = await readInstalledFamily(paths);
	const targetsThisFont = currentFamily?.toLowerCase().replace(/\s+/g, "").includes(needle.replace(/\s+/g, ""));
	if (targetsThisFont) {
		await removeRule(paths);
		await rm(join(defaultCacheDir(), "last-install.json"), { force: true });
		console.log(`${s.ok(ICON.OK)} removed the fontconfig rule (was targeting "${currentFamily}")`);
	}

	if (removedFiles === 0 && !targetsThisFont) {
		console.log(s.dim(`${ICON.RING} nothing installed matching "${flags.name}"`));
	} else {
		console.log(`\n${s.info("Restart hishell for this to take effect.")}`);
	}
}

async function cmdStatus(): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	const paths = hishellPaths();
	try {
		await assertSandbox(paths);
	} catch (err) {
		console.log(s.fail((err as Error).message));
		process.exitCode = 1;
		return;
	}

	const family = await readInstalledFamily(paths);
	console.log(
		family
			? `${s.ok(ICON.DOT)} configured: ${s.strong(family)}`
			: `${s.dim(ICON.RING)} ${s.dim("nothing configured yet — run: hishell-font install <name>")}`,
	);

	const candidateDirs = defaultFontInstallCandidates(homedir(), paths);
	for (const dir of candidateDirs) {
		let entries: string[];
		try {
			entries = await readdir(dir);
		} catch {
			continue;
		}
		const nerdFonts = entries.filter((e) => e.includes("NerdFont") && e.toLowerCase().endsWith(".ttf"));
		if (nerdFonts.length > 0) {
			console.log(`${s.dim(`  ${dir}:`)} ${nerdFonts.length} Nerd Font file(s)`);
		}
	}
}

async function cmdDoctor(flags: DoctorFlags): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	const paths = hishellPaths();
	const cacheDir = defaultCacheDir();

	console.log(`${s.brand("hishell-font doctor")}${s.dim(" — verifying the fontconfig setup")}`);
	console.log();

	if (flags.fix) {
		const result = await doctorFix(paths, cacheDir);
		if (result.fixed) {
			console.log(`${s.ok(ICON.OK)} replayed the rule for "${result.family}" from cached state`);
		} else {
			console.log(s.dim(`${ICON.SKIP} nothing to fix (no cached install state found)`));
		}
		console.log();
	}

	const checks = await runChecks(paths, { scratchDir: join(cacheDir, "verify-scratch") });
	for (const c of checks) console.log(checkLine(c.status, c.label, c.detail, s));

	const ok = allOk(checks);
	console.log();
	console.log(ok ? s.ok(`${ICON.OK} all checks passed`) : s.fail(`${ICON.FAIL} some checks failed`));
	process.exitCode = ok ? 0 : 1;
}

async function main(): Promise<void> {
	const es = createStyler(streamColor(process.stderr));
	let parsed: ParsedArgv;
	try {
		parsed = parseArgv(process.argv.slice(2));
	} catch (err) {
		console.error(`${es.fail(ICON.FAIL)} hishell-font: ${(err as Error).message}`);
		printHelp();
		process.exitCode = 1;
		return;
	}

	switch (parsed.command) {
		case "help":
			printHelp();
			return;
		case "version":
			console.log(`hishell-font ${pkg.version}`);
			return;
		case "list":
			await cmdList();
			return;
		case "install":
			await cmdInstall(parseInstallFlags(parsed.rest));
			return;
		case "uninstall":
			await cmdUninstall(parseUninstallFlags(parsed.rest));
			return;
		case "status":
			await cmdStatus();
			return;
		case "doctor":
			await cmdDoctor(parseDoctorFlags(parsed.rest));
			return;
	}
}

if (import.meta.main) {
	main().catch((err: Error) => {
		const es = createStyler(streamColor(process.stderr));
		if (err instanceof SandboxNotFoundError) {
			console.error(`${es.fail(ICON.FAIL)} ${err.message}`);
		} else {
			console.error(`${es.fail(ICON.FAIL)} hishell-font: ${err.message}`);
		}
		process.exit(1);
	});
}
