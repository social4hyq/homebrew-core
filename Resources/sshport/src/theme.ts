/**
 * Shared icon/color vocabulary for every sshport surface (table, banners,
 * doctor, the conflict warning). Deliberately a leaf module — depends only
 * on `types.ts` — so `portguard.ts` (the lowest-level module in this
 * project) can use it without inverting the dependency graph the way
 * importing from `tui.ts` would.
 *
 * Palette and icon choices were pinned during a design review, not picked
 * ad hoc:
 *   - Only four icon glyphs are used: ● ○ ⚠ ✗ (plus the already-shipping
 *     ✓). All are Unicode East-Asian-Width "Ambiguous", the same class as
 *     `─` (tui.ts's table rule), which is already confirmed to render
 *     single-width on this machine's terminal — see tui.ts's rule line.
 *     `.length === 1` is therefore both the correct string-padding measure
 *     *and* the correct rendered-column count for every icon here.
 *   - GRAY uses SGR 90 (bright black), not SGR 2 (dim) — `2` is
 *     unimplemented on a meaningful share of terminals and silently
 *     degrades to normal intensity, while `90` is a plain 16-color index
 *     every ANSI terminal honors.
 */
import type { PortState } from "./types.ts";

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

export interface StateStyle {
	icon: string;
	sgr: string;
}

/** Icon/color per port state, decided during design review — see the module doc comment. */
export const STATE_STYLE: Record<PortState, StateStyle> = {
	PENDING: { icon: ICON.RING, sgr: SGR.GRAY },
	CONNECTING: { icon: ICON.DOT, sgr: SGR.CYAN },
	ACTIVE: { icon: ICON.DOT, sgr: SGR.BOLD_GREEN },
	CONFLICT: { icon: ICON.WARN, sgr: SGR.BOLD_YELLOW },
	FAILED: { icon: ICON.FAIL, sgr: SGR.BOLD_RED },
	TEARDOWN: { icon: ICON.RING, sgr: SGR.GRAY },
};

/** Wraps `text` in the given SGR code(s) (e.g. "1;92" for bold bright green) when enabled; returns it unchanged otherwise. */
export function paint(text: string, sgr: string, enabled: boolean): string {
	return enabled ? `\x1b[${sgr}m${text}\x1b[0m` : text;
}

export function bold(text: string, enabled: boolean): string {
	return paint(text, SGR.BOLD, enabled);
}

/**
 * Composes a state's icon and label into one plain-text cell, e.g.
 * "● ACTIVE" — this happens *before* any column-width padding, so the
 * existing "pad every column to the widest value in this render" logic in
 * tui.ts naturally accounts for the icon without a structural change.
 * `icons:false` (non-TTY) degrades to the bare state name, mirroring the
 * existing `─`/`-` rule-character precedent.
 */
export function stateCell(state: PortState, opts: { icons: boolean }): string {
	if (!opts.icons) return state;
	return `${STATE_STYLE[state].icon} ${state}`;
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
