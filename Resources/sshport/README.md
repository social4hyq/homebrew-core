# sshport

Forward a remote Linux dev server's `localhost:PORT` listeners to the same
`localhost:PORT` on this machine — automatically, as the remote process
starts and stops. No manual `ssh -L`, no port renumbering, no re-typing a
password every session.

```
$ sshport up user@dev-box
sshport: connecting to user@dev-box...
✓ passwordless auth to user@dev-box is set up (~/.ssh/sshport_ed25519).

STATE   LOCAL            REMOTE PROC   UPTIME
ACTIVE  127.0.0.1:5173   vite          3m12s
```

The remote runs `vite` (or anything) bound to `127.0.0.1:5173`; your browser
opens `http://localhost:5173/` on this machine and it just works. Stop the
remote dev server and the tunnel disappears with it; start it again and
sshport picks it back up within a tick.

## Install

```
brew install sshport
```

## Usage

```
sshport up <[user@]host> [--daemon] [--interval ms] [--ports MIN-MAX]
                         [--exclude p1,p2,...] [--bind addr] [--port N]
sshport status <[user@]host>
sshport stop <[user@]host>
sshport setup <[user@]host> [--port N]   # bootstrap passwordless SSH auth
sshport doctor                           # check local prerequisites
```

`--port N` sets the ssh `-p` target for a host whose sshd isn't on the
default port 22 — no need to pre-declare a `Host` alias with a `Port` line
in `~/.ssh/config` just to use sshport. Only `up`/`setup` take it (`status`/
`stop` never open an SSH connection). It can also be set once per host as
`"sshPort"` in `~/.config/sshport/config.json` instead of retyping it every
run.

`up` runs in the foreground by default (Ctrl-C to stop, redraws a status
table on a TTY / prints one line per state change otherwise). Add `--daemon`
to run detached; `status`/`stop` then work against the pidfile and status
snapshot under `$XDG_STATE_HOME/sshport/<host>/` (falls back to
`~/.local/state/sshport/<host>/`).

`setup` (also run automatically by `up`) generates a dedicated
`~/.ssh/sshport_ed25519` keypair and installs it on the remote — you type
the account password once, interactively; sshport never reads, stores, or
transmits it. Every later connection uses only that dedicated key
(`IdentitiesOnly=yes`), never your regular `~/.ssh/id_*` identities.

## How it works

- **Discovery**: one long-lived `ssh -T` connection runs a small remote loop
  polling `ss -ltnp` (falling back to `netstat`). It reports only listeners
  attributable to your own SSH session (the `users:` field `ss` includes for
  your own sockets), filtered by port range / exclude / include.
- **Local port is never renumbered.** Before forwarding, sshport bind-probes
  the local port; if it's taken, the port goes into a `CONFLICT` state with a
  warning naming what's using it (via `lsof` if installed) and retries with
  backoff — it does **not** fall back to a different port.
- **One `ssh -N -L` process per forwarded port.** This machine's SSH
  ControlMaster mux socket doesn't work here (its `link()`-based handshake
  is rejected by the filesystem), so there's no way to add a forward to an
  already-running connection — each port gets its own process instead,
  which also means one port's failure never disturbs another's.
- **No orphaned processes.** The remote poll loop treats reads on its own
  stdin as a heartbeat: when the local `ssh` dies for any reason, the
  loop's next `read` hits EOF and it exits immediately, rather than the
  common `sleep`-loop bug that leaves it running forever on the remote.
- **No unix-domain sockets anywhere** (daemon status/pidfile are plain
  files) — this machine's filesystem doesn't support the hardlink operation
  several mux/IPC mechanisms rely on.

## Development

```
bun install
bun test              # unit suite (offline, no network required)
bun x tsc --noEmit
SSHPORT_IT_HOST=user@host bun test test/integration   # live, needs real ssh access
```

Source layout: `cli.ts`/`cli-args.ts` (entry point), `auth.ts` (key
bootstrap), `watcher.ts` (remote polling), `ss-parser.ts` (ss/netstat →
listeners), `state.ts` (per-port state machine + tick debounce),
`supervisor.ts` (wires watcher → state machine → tunnels), `tunnel.ts`
(per-port `ssh -N -L` process), `portguard.ts` (local bind probe + conflict
classification), `statestore.ts` (daemon status/pidfile), `config.ts`
(`~/.config/sshport/config.json`), `tui.ts` (rendering), `backoff.ts`.
