/**
 * Orchestrates one host's forwarding: folds RemoteWatcher ticks through the
 * state machine (state.ts), probes local ports (portguard.ts) before ever
 * spawning ssh, and owns the PortTunnel process per active port. This is
 * the piece cli.ts wires up for `sshport up`.
 */
import type { PortProbeResult } from "./portguard.ts";
import { reconcileTick, transition } from "./state.ts";
import type { TunnelHandlers } from "./tunnel.ts";
import type { HostConfig, RemoteListener, TunnelInfo } from "./types.ts";

export interface TunnelProcessLike {
	start(): Promise<void>;
	stop(): Promise<void>;
}

export interface SupervisorDeps {
	probePort: (port: number, addr: string) => Promise<PortProbeResult>;
	createTunnel: (port: number, remoteAddr: string, handlers: TunnelHandlers) => TunnelProcessLike;
	now: () => number;
}

export interface SupervisorHandlers {
	onChange?: (tunnels: TunnelInfo[]) => void;
	/**
	 * Fired once per port torn down because its remote listener disappeared
	 * (or on explicit stopAll()). Needed because a torn-down port is removed
	 * from the map reconcileTick() returns, so it's absent from the very
	 * next onChange — without this, cli.ts's non-TTY log mode would have no
	 * event to report "port N stopped forwarding" and the port would just
	 * silently vanish (found live: killing the remote dev server on 172.16.105.2
	 * produced no log line at all under the original onChange-only design).
	 */
	onTeardown?: (info: TunnelInfo) => void;
}

export class Supervisor {
	private tunnels = new Map<number, TunnelInfo>();
	private procs = new Map<number, TunnelProcessLike>();

	constructor(
		private config: HostConfig,
		private deps: SupervisorDeps,
		private handlers: SupervisorHandlers = {},
	) {}

	getTunnels(): TunnelInfo[] {
		return [...this.tunnels.values()];
	}

	/** Feed one RemoteWatcher tick (already filtered by ss-parser) through reconciliation, then act on the diff. */
	async onTick(listeners: readonly RemoteListener[]): Promise<void> {
		const now = this.deps.now();
		const { next, toStart, toStop } = reconcileTick(this.tunnels, listeners, now);
		this.tunnels = next;

		for (const info of toStop) {
			const proc = this.procs.get(info.port);
			this.procs.delete(info.port);
			if (proc) await proc.stop();
			this.handlers.onTeardown?.(info);
		}

		for (const info of toStart) {
			await this.attemptConnect(info.port);
		}

		await this.retrySweep(now);
		this.emitChange();
	}

	private activeOrConnectingCount(): number {
		let n = 0;
		for (const info of this.tunnels.values()) {
			if (info.state === "ACTIVE" || info.state === "CONNECTING") n++;
		}
		return n;
	}

	private async attemptConnect(port: number): Promise<void> {
		const info = this.tunnels.get(port);
		if (!info) return; // torn down before we got to it

		if (this.activeOrConnectingCount() >= this.config.maxTunnels) {
			this.tunnels.set(
				port,
				transition(info, "FAILED", this.deps.now(), `maxTunnels (${this.config.maxTunnels}) reached — not forwarding port ${port}`),
			);
			this.emitChange();
			return;
		}

		const probe = await this.deps.probePort(port, this.config.bindAddr);
		const current = this.tunnels.get(port);
		if (!current) return; // torn down while probing

		if (!probe.free) {
			this.tunnels.set(
				current.port,
				transition(current, "CONFLICT", this.deps.now(), `bind [${this.config.bindAddr}]:${port}: Address in use`),
			);
			this.emitChange();
			return;
		}

		this.tunnels.set(port, transition(current, "CONNECTING", this.deps.now()));
		this.emitChange();

		const proc = this.deps.createTunnel(port, current.remote.addr, {
			onUp: () => this.setState(port, "ACTIVE"),
			onConflict: (detail) => this.setState(port, "CONFLICT", detail),
			onFailed: (detail) => this.setState(port, "FAILED", detail),
			onExit: (code) => this.setState(port, "FAILED", `ssh exited ${code ?? "?"}`),
		});
		this.procs.set(port, proc);
		await proc.start();
	}

	private setState(port: number, state: "ACTIVE" | "CONFLICT" | "FAILED", detail?: string): void {
		const info = this.tunnels.get(port);
		if (!info) return; // already torn down
		this.tunnels.set(port, transition(info, state, this.deps.now(), detail));
		this.emitChange();
	}

	private async retrySweep(now: number): Promise<void> {
		for (const [port, info] of this.tunnels) {
			if ((info.state === "CONFLICT" || info.state === "FAILED") && info.nextRetryAt !== undefined && info.nextRetryAt <= now) {
				this.tunnels.set(port, transition(info, "PENDING", now));
				await this.attemptConnect(port);
			}
		}
	}

	private emitChange(): void {
		this.handlers.onChange?.(this.getTunnels());
	}

	/** Stops every running tunnel process and marks all remaining tunnels TEARDOWN — used on Ctrl-C / daemon stop. */
	async stopAll(): Promise<void> {
		for (const proc of this.procs.values()) {
			await proc.stop();
		}
		this.procs.clear();
		const now = this.deps.now();
		for (const [port, info] of this.tunnels) {
			if (info.state !== "TEARDOWN") {
				this.tunnels.set(port, transition(info, "TEARDOWN", now));
			}
		}
		this.emitChange();
	}
}
