/**
 * Shared icon/color vocabulary for CLI output (list/install/doctor/status).
 * Lifted from ohos-sshport's theme.ts — same palette and icon rationale
 * applies here (GRAY uses SGR 90, not the widely-unsupported SGR 2 "dim").
 */

export const SGR = {
	BOLD: "1",
	GRAY: "90",
	CYAN: "96",
	BOLD_GREEN: "1;92",
	BOLD_YELLOW: "1;93",
	BOLD_RED: "1;91",
	BOLD_CYAN: "1;96",
} as const;

export const ICON = {
	OK: "✓",
	WARN: "⚠",
	FAIL: "✗",
	DOT: "●",
	RING: "○",
	SKIP: "-",
} as const;

/** Wraps `text` in the given SGR code(s) when enabled; returns it unchanged otherwise. */
export function paint(text: string, sgr: string, enabled: boolean): string {
	return enabled ? `\x1b[${sgr}m${text}\x1b[0m` : text;
}

export function bold(text: string, enabled: boolean): string {
	return paint(text, SGR.BOLD, enabled);
}

export interface Styler {
	ok: (text: string) => string;
	warn: (text: string) => string;
	fail: (text: string) => string;
	info: (text: string) => string;
	dim: (text: string) => string;
	strong: (text: string) => string;
	brand: (text: string) => string;
}

/** Builds a set of semantic paint functions gated by a single enabled flag — every cli.ts command builds one of these from its own TTY/NO_COLOR check. */
export function createStyler(enabled: boolean): Styler {
	return {
		ok: (t) => paint(t, SGR.BOLD_GREEN, enabled),
		warn: (t) => paint(t, SGR.BOLD_YELLOW, enabled),
		fail: (t) => paint(t, SGR.BOLD_RED, enabled),
		info: (t) => paint(t, SGR.CYAN, enabled),
		dim: (t) => paint(t, SGR.GRAY, enabled),
		strong: (t) => bold(t, enabled),
		brand: (t) => paint(t, SGR.BOLD_CYAN, enabled),
	};
}

export type CheckStatus = "ok" | "warn" | "fail" | "skip";

const CHECK_ICON: Record<CheckStatus, string> = {
	ok: ICON.OK,
	warn: ICON.WARN,
	fail: ICON.FAIL,
	skip: ICON.SKIP,
};

/** One `doctor`-style line: "<icon> <label>: <detail>", icon/label/detail styled per status. */
export function checkLine(status: CheckStatus, label: string, detail: string, s: Styler): string {
	const icon = CHECK_ICON[status];
	const paintedIcon = status === "ok" ? s.ok(icon) : status === "warn" ? s.warn(icon) : status === "fail" ? s.fail(icon) : s.dim(icon);
	const paintedLabel = status === "skip" ? s.dim(label) : label;
	return `${paintedIcon} ${paintedLabel}: ${s.dim(detail)}`;
}
