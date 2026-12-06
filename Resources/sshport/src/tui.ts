/**
 * Terminal rendering. Two modes, chosen by the caller based on
 * `process.stdout.isTTY` (plan §6): a redrawn compact table for an
 * interactive terminal, or one-line-per-event logging for a piped/
 * non-interactive session. Both respect `NO_COLOR`; non-TTY output is
 * always plain regardless of NO_COLOR, since ANSI codes in a log file or
 * pipe are just noise.
 *
 * Icons/colors come from theme.ts, shared with cli.ts's banners and
 * portguard.ts's conflict warning so all of sshport's output uses one
 * vocabulary. `NO_COLOR` and "is this a TTY" are independent switches here:
 * NO_COLOR turns off ANSI color but the icons (plain Unicode, not color)
 * still show on a TTY; non-TTY turns off both (icons degrade to bare state
 * names, matching the existing `─`/`-` rule-character precedent).
 */
import { bold, paint, SGR, STATE_STYLE, stateCell } from "./theme.ts";
import type { TunnelInfo } from "./types.ts";

/** "0s" / "1m05s" / "1h01m" — seconds shown below a minute, MM:SS below an hour, HH:MM above. */
export function formatDuration(ms: number): string {
	const totalSec = Math.floor(ms / 1000);
	if (totalSec < 60) return `${totalSec}s`;
	const totalMin = Math.floor(totalSec / 60);
	const sec = totalSec % 60;
	if (totalMin < 60) return `${totalMin}m${String(sec).padStart(2, "0")}s`;
	const hr = Math.floor(totalMin / 60);
	const min = totalMin % 60;
	return `${hr}h${String(min).padStart(2, "0")}m`;
}

function padCell(text: string, width: number): string {
	return text.length >= width ? text : text + " ".repeat(width - text.length);
}

export interface TableRenderOptions {
	isTTY: boolean;
	noColor: boolean;
	now: number;
}

const GUTTER = "  ";

/**
 * Compact status table. sshport's contract is "local port === remote port"
 * (plan requirement), so the LOCAL column deliberately reuses `t.port`
 * rather than tracking a separately-configurable bind port.
 *
 * Every column is padded to the widest value actually present in this
 * render (header included) so rows stay aligned regardless of how many
 * digits a port has or how long a process name is. The STATE cell's icon
 * (e.g. "● ACTIVE") is composed *before* this padding step, so it flows
 * through the same width calculation automatically — no separate icon
 * column, no special case, and therefore no way to reintroduce the
 * only-STATE-was-padded alignment bug fixed previously.
 */
export function renderTunnelTable(tunnels: TunnelInfo[], opts: TableRenderOptions): string {
	if (tunnels.length === 0) return "no active tunnels";
	const color = opts.isTTY && !opts.noColor;
	const icons = opts.isTTY;

	const rows = tunnels
		.slice()
		.sort((a, b) => a.port - b.port)
		.map((t) => ({
			state: t.state,
			stateText: stateCell(t.state, { icons }),
			local: `127.0.0.1:${t.port}`,
			proc: t.remote.proc ?? "-",
			uptime: formatDuration(Math.max(0, opts.now - t.since)),
			detail: t.lastError ?? "",
		}));
	const hasDetail = rows.some((r) => r.detail);

	const headers = { state: "STATE", local: "LOCAL", proc: "REMOTE PROC", uptime: "UPTIME" };
	const cols = ["state", "local", "proc", "uptime"] as const;
	const widths: Record<(typeof cols)[number], number> = {
		state: Math.max(headers.state.length, ...rows.map((r) => r.stateText.length)),
		local: Math.max(headers.local.length, ...rows.map((r) => r.local.length)),
		proc: Math.max(headers.proc.length, ...rows.map((r) => r.proc.length)),
		uptime: Math.max(headers.uptime.length, ...rows.map((r) => r.uptime.length)),
	};

	const headerCells = cols.map((c) => bold(padCell(headers[c], widths[c]), color));
	const headerLine = (hasDetail ? [...headerCells, bold("DETAIL", color)] : headerCells).join(GUTTER).trimEnd();

	let ruleWidth = cols.reduce((sum, c) => sum + widths[c], 0) + GUTTER.length * (cols.length - 1);
	if (hasDetail) ruleWidth += GUTTER.length + "DETAIL".length;
	const ruleChar = icons ? "─" : "-";
	const ruleLine = paint(ruleChar.repeat(ruleWidth), SGR.GRAY, color);

	const bodyLines = rows.map((r) => {
		const cells = [
			paint(padCell(r.stateText, widths.state), STATE_STYLE[r.state].sgr, color),
			padCell(r.local, widths.local),
			padCell(r.proc, widths.proc),
			padCell(r.uptime, widths.uptime),
		];
		const joined = cells.join(GUTTER);
		// Only trim when there's no detail to append — trimming first and then appending
		// detail would make each row's detail start at a different column depending on how
		// much padding *that row's own* uptime string happened to need (the original bug).
		return r.detail ? `${joined}${GUTTER}${r.detail}` : joined.trimEnd();
	});

	return [headerLine, ruleLine, ...bodyLines].join("\n");
}

export interface LogLineOptions {
	noColor: boolean;
	now: number;
}

/** One line per tunnel, for non-TTY output. Always plain text — never colorized, no icons, regardless of noColor. This is the machine-readable stream the integration suite greps. */
export function renderLogLine(t: TunnelInfo, opts: LogLineOptions): string {
	const uptime = formatDuration(Math.max(0, opts.now - t.since));
	const parts = [`[${t.state}]`, `127.0.0.1:${t.port}`, t.remote.proc ?? "-", uptime];
	if (t.lastError) parts.push(t.lastError);
	return parts.join(" ");
}
