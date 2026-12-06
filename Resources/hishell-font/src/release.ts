/**
 * nerd-fonts GitHub release metadata: fetch, cache, and an offline fallback for the pinned
 * default tag.
 *
 * Only .tar.xz assets are surfaced — .zip assets are the same font files ~10x larger
 * (confirmed for FiraCode: 3.0MB vs 28.1MB in v3.5.0) and this tool always installs via
 * tar.xz (see download.ts).
 *
 * The GitHub REST API is unauthenticated here (60 req/hour/IP) and each tagged release's
 * asset list is immutable once published, so a cache hit never needs a TTL — once fetched,
 * a given tag's metadata is cached indefinitely at cacheDir/release-<tag>.json.
 */
import { readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import builtinV3_5_0 from "./nerdfonts-release-v3.5.0.json" with { type: "json" };

/** The nerd-fonts release this tool defaults to and ships an offline fallback dataset for — pinned, not "latest", so `hishell-font install <name>` is reproducible across runs and machines. */
export const DEFAULT_RELEASE_TAG = "v3.5.0";

const GITHUB_API_BASE = "https://api.github.com/repos/ryanoasis/nerd-fonts/releases/tags";

export interface FontAsset {
	/** Font family name as nerd-fonts publishes it, e.g. "FiraCode" (no .tar.xz suffix). */
	name: string;
	url: string;
	size: number;
	/** Lowercase hex, no "sha256:" prefix. */
	sha256: string;
}

export interface ReleaseInfo {
	tag: string;
	assets: FontAsset[];
}

const BUILTIN_RELEASES: Record<string, FontAsset[]> = {
	[DEFAULT_RELEASE_TAG]: builtinV3_5_0 as FontAsset[],
};

interface GitHubReleaseAsset {
	name: string;
	size: number;
	digest?: string;
	browser_download_url: string;
}

interface GitHubReleaseResponse {
	tag_name: string;
	assets: GitHubReleaseAsset[];
}

function parseGitHubResponse(tag: string, body: GitHubReleaseResponse): ReleaseInfo {
	const assets: FontAsset[] = [];
	for (const a of body.assets) {
		if (!a.name.endsWith(".tar.xz")) continue;
		if (!a.digest?.startsWith("sha256:")) continue;
		assets.push({
			name: a.name.slice(0, -".tar.xz".length),
			url: a.browser_download_url,
			size: a.size,
			sha256: a.digest.slice("sha256:".length),
		});
	}
	return { tag, assets };
}

async function readCache(cacheDir: string, tag: string): Promise<ReleaseInfo | undefined> {
	try {
		const raw = await readFile(join(cacheDir, `release-${tag}.json`), "utf8");
		const parsed = JSON.parse(raw) as ReleaseInfo;
		if (parsed.tag === tag && Array.isArray(parsed.assets)) return parsed;
		return undefined;
	} catch {
		// Missing or corrupt cache is not fatal — just means we go fetch it again.
		return undefined;
	}
}

async function writeCache(cacheDir: string, info: ReleaseInfo): Promise<void> {
	await Bun.$`mkdir -p ${cacheDir}`.quiet();
	await writeFile(join(cacheDir, `release-${info.tag}.json`), JSON.stringify(info), "utf8");
}

export interface FetchReleaseOptions {
	/** Injectable for tests; defaults to the global fetch. */
	fetch?: typeof fetch;
	cacheDir: string;
}

/**
 * Resolves release metadata for `tag` in this order: on-disk cache → live GitHub API call
 * (cached on success) → built-in offline dataset (only defined for DEFAULT_RELEASE_TAG).
 * Throws if all three are unavailable.
 */
export async function fetchReleaseInfo(tag: string, opts: FetchReleaseOptions): Promise<ReleaseInfo> {
	const cached = await readCache(opts.cacheDir, tag);
	if (cached) return cached;

	const doFetch = opts.fetch ?? fetch;
	try {
		const res = await doFetch(`${GITHUB_API_BASE}/${tag}`);
		if (!res.ok) throw new Error(`GitHub API returned ${res.status}`);
		const body = (await res.json()) as GitHubReleaseResponse;
		const info = parseGitHubResponse(tag, body);
		await writeCache(opts.cacheDir, info).catch(() => {
			// A cache write failure shouldn't fail the whole call — we already have the data.
		});
		return info;
	} catch (err) {
		const builtin = BUILTIN_RELEASES[tag];
		if (builtin) return { tag, assets: builtin };
		throw new Error(
			`could not fetch nerd-fonts release metadata for "${tag}" (${(err as Error).message}), ` +
				"and no offline fallback is built in for this tag " +
				`(only ${DEFAULT_RELEASE_TAG} ships one). Check network access or pass --release ${DEFAULT_RELEASE_TAG}.`,
		);
	}
}

export function findAsset(release: ReleaseInfo, fontName: string): FontAsset | undefined {
	const needle = fontName.toLowerCase();
	return release.assets.find((a) => a.name.toLowerCase() === needle);
}

export function listFontNames(release: ReleaseInfo): string[] {
	return release.assets.map((a) => a.name).sort((a, b) => a.localeCompare(b));
}
