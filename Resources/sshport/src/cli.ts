#!/usr/bin/env bun
/**
 * sshport — composition root. Wires config/auth/watcher/supervisor/tunnel/
 * statestore/tui together into the `up`/`status`/`stop`/`setup`/`doctor`
 * subcommands. Argument parsing itself lives in cli-args.ts (unit tested);
 * everything here is I/O orchestration, exercised by the integration suite
 * against the verification host rather than mocked unit tests.
 */
import { mkdir, stat } from "node:fs/promises";
import { createServer } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";
import pkg from "../package.json" with { type: "json" };
import { setupAuth } from "./auth.ts";
import {
	type ParsedArgv,
	type SetupFlags,
	type StatusFlags,
	type UpFlags,
	parseArgv,
	parseSetupFlags,
	parseStatusFlags,
	parseUpFlags,
} from "./cli-args.ts";
import { defaultConfigPath, getHostConfig, loadConfig } from "./config.ts";
import { buildConflictWarning, detectOccupant, isLsofAvailable, probePort } from "./portguard.ts";
import {
	hostStateDir,
	isAlive,
	pidfilePath,
	readStatus,
	statusPath,
	stopByPidfile,
	writePidfile,
	writeStatus,
} from "./statestore.ts";
import { Supervisor } from "./supervisor.ts";
import { checkLine, createStyler, ICON } from "./theme.ts";
import { PortTunnel } from "./tunnel.ts";
import { renderLogLine, renderTunnelTable } from "./tui.ts";
import type { HostConfig, StatusSnapshot, TunnelInfo } from "./types.ts";
import { RemoteWatcher } from "./watcher.ts";

function defaultKeyPath(): string {
	return join(homedir(), ".ssh", "sshport_ed25519");
}

function defaultStateBaseDir(): string {
	const base = process.env.XDG_STATE_HOME || join(homedir(), ".local", "state");
	return join(base, "sshport");
}

/** Whether ANSI color is appropriate for `stream` right now — a TTY, and NO_COLOR isn't set. Independent per-stream since stdout and stderr can point to different places (e.g. `--daemon` redirects stderr into daemon.log while stdout goes nowhere). */
function streamColor(stream: { isTTY?: boolean }): boolean {
	return (stream.isTTY ?? false) && !process.env.NO_COLOR;
}

function printHelp(): void {
	console.log(`sshport ${pkg.version} — forward a remote dev server's localhost ports to the
same localhost ports on this machine, automatically, as they start and stop.

Usage:
  sshport up <[user@]host> [--daemon] [--interval ms] [--ports MIN-MAX]
                           [--exclude p1,p2,...] [--bind addr] [--port N]
  sshport status <[user@]host> [--watch] [--interval ms]
  sshport stop <[user@]host>
  sshport setup <[user@]host> [--port N]  # bootstrap passwordless SSH auth
  sshport doctor                   # check local prerequisites
  sshport --version | --help

  --port N   ssh -p target for a host whose sshd isn't on the default port
             22 (can also be set as "sshPort" per host in config.json).
`);
}

async function cmdDoctor(): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	let ok = true;

	console.log(`${s.brand("sshport doctor")}${s.dim(" — local prerequisites")}`);
	console.log();

	const ssh = Bun.which("ssh");
	console.log(checkLine(ssh ? "ok" : "fail", "ssh", ssh ?? "not found in PATH", s));
	if (!ssh) ok = false;

	const sshKeygen = Bun.which("ssh-keygen");
	console.log(checkLine(sshKeygen ? "ok" : "fail", "ssh-keygen", sshKeygen ?? "not found in PATH", s));
	if (!sshKeygen) ok = false;

	const keyPath = defaultKeyPath();
	if (await Bun.file(keyPath).exists()) {
		const mode = (await stat(keyPath)).mode & 0o777;
		const okPerm = mode === 0o600;
		console.log(
			checkLine(
				okPerm ? "ok" : "warn",
				"identity key",
				`${keyPath} (mode ${mode.toString(8)}${okPerm ? "" : ", expected 600"})`,
				s,
			),
		);
	} else {
		console.log(checkLine("skip", "identity key", 'not yet generated (run "sshport setup <host>")', s));
	}

	const lsof = Bun.which("lsof");
	console.log(
		checkLine(
			lsof ? "ok" : "skip",
			"lsof",
			lsof ?? "not installed (optional; improves port-conflict diagnostics — brew install lsof)",
			s,
		),
	);

	// Self-check for plan validation #4: this machine's netstat can't see its own
	// listeners, so the bind-probe is the only reliable conflict signal — confirm it works.
	const held = createServer();
	await new Promise<void>((resolve) => held.listen(0, "127.0.0.1", resolve));
	const heldPort = (held.address() as { port: number }).port;
	const probe = await probePort(heldPort, "127.0.0.1");
	await new Promise<void>((resolve) => held.close(() => resolve()));
	const probeOk = probe.free === false;
	console.log(
		checkLine(
			probeOk ? "ok" : "fail",
			"local port-conflict detection",
			probeOk ? "working" : "UNEXPECTED — did not detect the occupied port",
			s,
		),
	);
	if (!probeOk) ok = false;

	console.log();
	console.log(ok ? s.ok(`${ICON.OK} all checks passed`) : s.fail(`${ICON.FAIL} some checks failed`));
	process.exit(ok ? 0 : 1);
}

async function cmdSetup(host: string, port?: number): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	const keyPath = defaultKeyPath();
	console.log(`${s.brand("sshport")}: bootstrapping passwordless auth to ${s.strong(host)}`);
	console.log(s.dim(`(you may be prompted for ${host}'s password once — sshport never stores it)`));
	const result = await setupAuth(host, keyPath, {}, port);
	if (result.alreadyAuthenticated) {
		console.log(`${s.ok(ICON.OK)} ${host} already authenticates with ${s.dim(keyPath)} — nothing to do.`);
	} else {
		console.log(
			`${s.ok(ICON.OK)} installed a new key (${s.dim(`${keyPath}.pub`)}) and confirmed passwordless login to ${s.strong(host)}.`,
		);
	}
}

function snapshotToTunnels(snapshot: StatusSnapshot): TunnelInfo[] {
	return snapshot.tunnels.map((t) => ({
		port: t.port,
		state: t.state,
		remote: { addr: "127.0.0.1", port: t.port, proc: t.remoteProc },
		since: t.since,
		presentTicks: 0,
		absentTicks: 0,
		attempt: t.attempt,
		lastError: t.lastError,
	}));
}

function printStatusSnapshot(host: string, snapshot: StatusSnapshot | null, opts: { isTTY: boolean; noColor: boolean }): void {
	const s = createStyler(opts.isTTY && !opts.noColor);
	if (!snapshot) {
		console.log(s.dim(`${ICON.RING} no sshport session recorded for ${host}`));
		return;
	}
	const alive = isAlive(snapshot.pid);
	const statusLabel = alive
		? `${s.ok(ICON.DOT)} ${s.ok("running")}`
		: `${s.warn(ICON.WARN)} ${s.warn("STALE — process not found")}`;
	console.log(
		`${statusLabel} ${s.dim(`(pid ${snapshot.pid})`)} — ${s.strong(host)}\n` +
			`${s.dim(`started ${new Date(snapshot.startedAt).toLocaleString()}, updated ${new Date(snapshot.updatedAt).toLocaleString()}`)}\n`,
	);
	console.log(
		renderTunnelTable(snapshotToTunnels(snapshot), { isTTY: opts.isTTY, noColor: opts.noColor, now: Date.now() }),
	);
}

const DEFAULT_STATUS_WATCH_INTERVAL_MS = 1000;

async function cmdStatus(flags: StatusFlags): Promise<void> {
	const path = statusPath(defaultStateBaseDir(), flags.host);
	const isTTY = process.stdout.isTTY ?? false;
	const noColor = !!process.env.NO_COLOR;
	const s = createStyler(isTTY && !noColor);

	if (!flags.watch) {
		printStatusSnapshot(flags.host, await readStatus(path), { isTTY, noColor });
		return;
	}

	// Read-only poller — nothing to tear down, so an immediate exit on Ctrl-C is safe (unlike
	// `up`'s shutdown(), which must stop tunnel processes first).
	process.on("SIGINT", () => process.exit(0));
	process.on("SIGTERM", () => process.exit(0));

	const interval = flags.interval ?? DEFAULT_STATUS_WATCH_INTERVAL_MS;
	for (;;) {
		const snapshot = await readStatus(path);
		if (isTTY) process.stdout.write("\x1b[2J\x1b[H");
		console.log(`${s.brand("sshport status")} — ${s.strong(flags.host)}  ${s.dim("(Ctrl-C to stop watching)")}\n`);
		printStatusSnapshot(flags.host, snapshot, { isTTY, noColor });
		await Bun.sleep(interval);
	}
}

async function cmdStop(host: string): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	const result = await stopByPidfile(pidfilePath(defaultStateBaseDir(), host));
	if (result.stopped) {
		console.log(`${s.ok(ICON.OK)} sent SIGTERM to sshport daemon for ${s.strong(host)} ${s.dim(`(pid ${result.pid})`)}`);
	} else if (result.pid !== undefined) {
		console.log(`${s.warn(ICON.WARN)} sshport daemon for ${host} was not running ${s.dim(`(stale pid ${result.pid})`)}`);
	} else {
		console.log(s.dim(`${ICON.RING} no sshport daemon recorded for ${host}`));
	}
}

function applyFlagOverrides(base: HostConfig, flags: UpFlags): HostConfig {
	return {
		...base,
		...(flags.interval !== undefined ? { interval: flags.interval } : {}),
		...(flags.ports !== undefined ? { portRange: flags.ports } : {}),
		...(flags.exclude !== undefined ? { exclude: flags.exclude } : {}),
		...(flags.bind !== undefined ? { bindAddr: flags.bind } : {}),
		...(flags.port !== undefined ? { sshPort: flags.port } : {}),
	};
}

async function spawnDaemon(host: string, flags: UpFlags, baseDir: string): Promise<void> {
	const s = createStyler(streamColor(process.stdout));
	const dir = hostStateDir(baseDir, host);
	await mkdir(dir, { recursive: true });
	const logPath = join(dir, "daemon.log");

	const args = [String(process.argv[1]), "up", host, "--foreground"];
	if (flags.interval !== undefined) args.push("--interval", String(flags.interval));
	if (flags.ports) args.push("--ports", `${flags.ports[0]}-${flags.ports[1]}`);
	if (flags.exclude) args.push("--exclude", flags.exclude.join(","));
	if (flags.bind) args.push("--bind", flags.bind);
	if (flags.port !== undefined) args.push("--port", String(flags.port));

	const child = Bun.spawn([process.execPath, ...args], {
		stdin: "ignore",
		stdout: Bun.file(logPath),
		stderr: Bun.file(logPath),
	});
	child.unref();
	await writePidfile(pidfilePath(baseDir, host), child.pid);

	console.log(`${s.ok(ICON.DOT)} ${s.brand("sshport")} daemon started for ${s.strong(host)} ${s.dim(`(pid ${child.pid})`)}`);
	console.log(`${s.dim("  logs:   ")}${logPath}`);
	console.log(`${s.dim("  status: ")}${s.info(`sshport status ${host}`)}`);
	console.log(`${s.dim("  stop:   ")}${s.info(`sshport stop ${host}`)}`);
}

async function cmdUp(flags: UpFlags): Promise<void> {
	const { host } = flags;
	const baseDir = defaultStateBaseDir();

	if (flags.daemon && !flags.foreground) {
		await spawnDaemon(host, flags, baseDir);
		return;
	}

	const keyPath = defaultKeyPath();
	const fileConfig = await loadConfig(defaultConfigPath());
	const hostConfig = applyFlagOverrides(getHostConfig(fileConfig, host), flags);

	const startedAt = Date.now();
	const isTTY = process.stdout.isTTY ?? false;
	const noColor = !!process.env.NO_COLOR;
	const s = createStyler(isTTY && !noColor);
	// stderr is judged separately from stdout: `--daemon` redirects stderr into daemon.log
	// (a file, never a TTY) while stdout may differ, so the two color decisions can diverge.
	const es = createStyler(streamColor(process.stderr));
	const lastLoggedState = new Map<number, string>();

	console.log(`${s.brand("sshport")}: connecting to ${s.strong(host)}...`);
	const authResult = await setupAuth(host, keyPath, {}, hostConfig.sshPort);
	if (!authResult.alreadyAuthenticated) {
		console.log(`${s.ok(ICON.OK)} passwordless auth to ${s.strong(host)} is set up ${s.dim(`(${keyPath})`)}.`);
	}

	// Prints the friendly, actionable block (port, remote proc, occupant via lsof if available,
	// retry countdown, and an explicit "will not pick a different port" statement) instead of
	// just the raw ssh stderr text. Always goes to stderr — independent of stdout's table
	// redraw/clear (TTY) or plain log lines (non-TTY) — and fires once per CONFLICT entry, not
	// on every retry (see the dedup check in redraw() below), so a long backoff doesn't spam.
	async function announceConflict(t: TunnelInfo): Promise<void> {
		const retryInSeconds = t.nextRetryAt !== undefined ? Math.max(0, Math.round((t.nextRetryAt - Date.now()) / 1000)) : 0;
		const occupant = await detectOccupant(t.port);
		console.error(
			buildConflictWarning(
				{
					port: t.port,
					remoteProc: t.remote.proc,
					lsofAvailable: isLsofAvailable(),
					occupant,
					retryInSeconds,
				},
				{ color: streamColor(process.stderr) },
			),
		);
	}

	function redraw(tunnels: TunnelInfo[]): void {
		for (const t of tunnels) {
			const prevState = lastLoggedState.get(t.port);
			if (prevState === t.state) continue;
			const enteringConflict = t.state === "CONFLICT" && prevState !== "CONFLICT";
			lastLoggedState.set(t.port, t.state);
			// Both fire on entering CONFLICT: the friendly block (announceConflict, stderr) for a
			// human, and the plain log line (stdout, non-TTY only) so state transitions stay
			// greppable/machine-readable — this used to be an either/or, which silently dropped
			// the literal "[CONFLICT]" signal the integration suite (and any log scraper) depends
			// on the moment announceConflict was wired up.
			if (enteringConflict) {
				void announceConflict(t);
			}
			if (!isTTY) {
				console.log(renderLogLine(t, { noColor, now: Date.now() }));
			}
		}
		if (isTTY) {
			process.stdout.write("\x1b[2J\x1b[H");
			process.stdout.write(`${s.brand("sshport")} — ${s.strong(host)}  ${s.dim("(Ctrl-C to stop)")}\n\n`);
			process.stdout.write(`${renderTunnelTable(tunnels, { isTTY, noColor, now: Date.now() })}\n`);
		}
	}

	// A torn-down port is removed from `tunnels` the same tick it's torn down (see
	// Supervisor.onTeardown's doc comment), so redraw()'s "state changed" diff never sees it
	// go missing — without this, non-TTY log mode reports nothing when a remote dev server
	// stops (verified live against 172.16.105.2: killing the remote listener produced no
	// output at all until this was added).
	function logTeardown(info: TunnelInfo): void {
		lastLoggedState.delete(info.port);
		if (!isTTY) {
			console.log(renderLogLine({ ...info, state: "TEARDOWN" }, { noColor, now: Date.now() }));
		}
	}

	async function persistStatus(tunnels: TunnelInfo[]): Promise<void> {
		const snapshot: StatusSnapshot = {
			host,
			pid: process.pid,
			startedAt,
			updatedAt: Date.now(),
			tunnels: tunnels.map((t) => ({
				port: t.port,
				state: t.state,
				remoteProc: t.remote.proc,
				since: t.since,
				attempt: t.attempt,
				lastError: t.lastError,
			})),
		};
		await writeStatus(statusPath(baseDir, host), snapshot).catch((err: Error) => {
			console.error(`${es.fail(ICON.FAIL)} sshport: failed to write status: ${err.message}`);
		});
	}

	const supervisor = new Supervisor(
		hostConfig,
		{
			probePort,
			createTunnel: (port, remoteAddr, handlers) =>
				new PortTunnel(host, keyPath, port, hostConfig.bindAddr, remoteAddr, handlers, undefined, undefined, hostConfig.sshPort),
			now: () => Date.now(),
		},
		{
			onChange: (tunnels) => {
				redraw(tunnels);
				void persistStatus(tunnels);
			},
			onTeardown: (info) => logTeardown(info),
		},
	);

	if (flags.foreground) {
		await writePidfile(pidfilePath(baseDir, host), process.pid).catch(() => {});
	}

	// Ticks arrive on their own cadence from the watcher; serialize them
	// through the supervisor so two ticks never race on the same tunnel map.
	let chain: Promise<void> = Promise.resolve();
	const watcher = new RemoteWatcher(host, keyPath, hostConfig, {
		onTick: (listeners) => {
			chain = chain
				.then(() => supervisor.onTick(listeners))
				.catch((err: Error) => console.error(`${es.fail(ICON.FAIL)} sshport: tick handling error: ${err.message}`));
		},
		onReconnecting: (delayMs, attempt) => {
			if (!isTTY) console.log(`[watcher] reconnecting to ${host} in ${Math.round(delayMs / 1000)}s (attempt ${attempt})`);
		},
		onError: (message) => console.error(`${es.warn(ICON.WARN)} [watcher] ${message}`),
	});

	let shuttingDown = false;
	async function shutdown(): Promise<void> {
		if (shuttingDown) return;
		shuttingDown = true;
		console.log(s.dim("\nsshport: shutting down..."));
		await watcher.stop();
		await chain.catch(() => {});
		await supervisor.stopAll();
		// supervisor.stopAll()'s onChange->persistStatus() is fire-and-forget (the normal
		// high-frequency path can't await every write), so it races process.exit() below and
		// can be lost — verified live: `sshport stop` left status.json showing the last
		// tunnel as stale ACTIVE instead of TEARDOWN. Await one final write explicitly.
		await persistStatus(supervisor.getTunnels());
		process.exit(0);
	}
	process.on("SIGINT", () => void shutdown());
	process.on("SIGTERM", () => void shutdown());
	process.on("SIGHUP", () => void shutdown());

	await watcher.start();
	await new Promise<void>(() => {}); // keep the process alive; shutdown() exits explicitly
}

async function main(): Promise<void> {
	const es = createStyler(streamColor(process.stderr));
	let parsed: ParsedArgv;
	try {
		parsed = parseArgv(process.argv.slice(2));
	} catch (err) {
		console.error(`${es.fail(ICON.FAIL)} sshport: ${(err as Error).message}`);
		printHelp();
		process.exitCode = 1;
		return;
	}

	switch (parsed.command) {
		case "help":
			printHelp();
			return;
		case "version":
			console.log(`sshport ${pkg.version}`);
			return;
		case "doctor":
			await cmdDoctor();
			return;
		case "setup": {
			const flags: SetupFlags = parseSetupFlags(parsed.rest);
			await cmdSetup(flags.host, flags.port);
			return;
		}
		case "status": {
			const flags = parseStatusFlags(parsed.rest);
			await cmdStatus(flags);
			return;
		}
		case "stop": {
			const host = parsed.rest[0];
			if (!host) throw new Error("sshport stop: missing [user@]host argument");
			await cmdStop(host);
			return;
		}
		case "up": {
			const flags = parseUpFlags(parsed.rest);
			await cmdUp(flags);
			return;
		}
	}
}

if (import.meta.main) {
	main().catch((err: Error) => {
		const es = createStyler(streamColor(process.stderr));
		console.error(`${es.fail(ICON.FAIL)} sshport: ${err.message}`);
		process.exit(1);
	});
}
