/**
 * Download-and-verify + tar.xz extraction. The GitHub API's per-asset `digest` field (see
 * release.ts) is the trust anchor — every download is hashed in memory *before* anything
 * touches disk, so a checksum mismatch never leaves a partial or corrupt archive behind for
 * a later step to trip over.
 */
import { mkdir } from "node:fs/promises";
import type { FontAsset } from "./release.ts";

export class ChecksumMismatchError extends Error {
	override readonly name = "ChecksumMismatchError";
}

export interface DownloadOptions {
	/** Injectable for tests; defaults to the global fetch. */
	fetch?: typeof fetch;
}

/** Downloads `asset.url` and verifies it against `asset.sha256` before writing `destPath`. */
export async function downloadVerified(asset: FontAsset, destPath: string, opts: DownloadOptions = {}): Promise<void> {
	const doFetch = opts.fetch ?? fetch;
	const res = await doFetch(asset.url);
	if (!res.ok) {
		throw new Error(`download failed: HTTP ${res.status} for ${asset.url}`);
	}
	const bytes = new Uint8Array(await res.arrayBuffer());

	const hasher = new Bun.CryptoHasher("sha256");
	hasher.update(bytes);
	const actual = hasher.digest("hex");
	if (actual !== asset.sha256) {
		throw new ChecksumMismatchError(
			`checksum mismatch for ${asset.name}: expected sha256 ${asset.sha256}, got ${actual}. ` +
				"The download may have been corrupted or intercepted — try again.",
		);
	}

	await Bun.write(destPath, bytes);
}

export interface ExtractOptions {
	/** Overrides the `tar` binary used (tests, or a formula wrapper pinning $HOMEBREW_PREFIX/opt/gnu-tar/bin/tar). Defaults to whatever `tar` resolves to on PATH. */
	tarBin?: string;
}

/** Extracts a .tar.xz archive into destDir (created if missing) via `tar -xJf`. */
export async function extractTarXz(archivePath: string, destDir: string, opts: ExtractOptions = {}): Promise<void> {
	await mkdir(destDir, { recursive: true });
	const tarBin = opts.tarBin ?? Bun.which("tar") ?? "tar";
	const proc = Bun.spawn([tarBin, "-xJf", archivePath, "-C", destDir], { stdout: "ignore", stderr: "pipe" });
	const code = await proc.exited;
	if (code !== 0) {
		const stderr = await new Response(proc.stderr).text();
		throw new Error(`tar extraction of ${archivePath} failed (exit ${code}): ${stderr.trim()}`);
	}
}
