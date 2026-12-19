#!/bin/bash
# Start the OHOS container and apply one-time config.
source "$(dirname "$0")/lib.sh"

# Private per-formula images (bottle-build's `image` input) are pulled from
# ghcr with GITHUB_TOKEN (callers pass it as GHCR_TOKEN); public registries
# never take this path.
case "${IMAGE:-}" in
  ghcr.io/*)
    if [ -n "${GHCR_TOKEN:-}" ]; then
      printf '%s' "$GHCR_TOKEN" | docker login ghcr.io \
        -u "${GITHUB_ACTOR:-github-actions}" --password-stdin
    else
      echo "::warning::ghcr.io image and no GHCR_TOKEN; pulling unauthenticated (public images only)"
    fi
    ;;
esac

docker pull "$IMAGE"
DOCKER_VOLUMES=(-v "$GITHUB_WORKSPACE:$TAP_IN_CONTAINER")
if [ -n "${OHOS_BUILD_CACHE_DIR:-}" ]; then
  mkdir -p "$OHOS_BUILD_CACHE_DIR/ccache" "$OHOS_BUILD_CACHE_DIR/sccache" "$OHOS_BUILD_CACHE_DIR/zig"
  DOCKER_VOLUMES+=(-v "$OHOS_BUILD_CACHE_DIR:/var/cache/ohos-build")
fi
# seccomp=unconfined: default docker profile blocks io_uring_setup, killing bun
docker run -d --name "$CONTAINER" --init \
  --security-opt seccomp=unconfined \
  "${DOCKER_VOLUMES[@]}" \
  "$IMAGE" sleep infinity

# The self-hosted runner's umask creates the bind-mounted checkout as 660.
# Homebrew audit requires formula files to be world-readable; normalize the
# mounted tap before any brew readall/audit step runs.
cexec "find '$TAP_IN_CONTAINER/Formula' -type f -name '*.rb' -exec chmod a+r {} +"

# musl tmpfile() hardcoded path + /system/bin/sh + /system/lib/ld-musl
# (bottle ELFs' PT_INTERP targets the real-device path).
#
# /data/storage/el2/base/tmp is the app-sandbox scratch dir a real device
# always has, but the image's build.sh only pre-creates base/{files,cache}.
# bun's OHOS build hardcodes its `node` -> bun shim dir under it
# (BUN_NODE_DIR=/data/storage/el2/base/tmp/bun-node-<sha>) and does NOT create
# the parents: with the dir missing, bunx silently skips the shim and any
# node-shebang CLI then dies with "env: node: No such file or directory"
# (exit 127) -- which is what `bunx cowsay` in bun's test hits in the
# bottle-only container (issue #593: a bottle install leaves no usable node
# on the test PATH, so the shim is the only way that test can pass). Do not
# drop without a daily-regression run.
cexec 'mkdir -p /data/local/tmp /data/storage/el2/base/tmp /system/bin /system/lib &&
  ln -sf /bin/sh /system/bin/sh &&
  ln -sf /lib/ld-musl-aarch64.so.1 /system/lib/ld-musl-aarch64.so.1'

# cargo sparse protocol straight to crates.io (git protocol too slow on Azure)
cexec 'mkdir -p /root/.cargo && printf "[registries.crates-io]\nprotocol = \"sparse\"\n\n[net]\ngit-fetch-with-cli = true\nretry = 3\n" > /root/.cargo/config.toml'

cexec 'brew --version && brew tap'

# harmonybrew/core is baked into the ci-runner image at whatever snapshot
# Harmonybrew's own image build last had -- not kept current with their tap's
# git history (confirmed 2026-09-08: a same-day upstream formula merge was
# still missing after two consecutive ci-runner image resyncs on our side).
# Formula dependency resolution against it (e.g. bare `llvm@21`/`lld@21` in
# bun*/node-ohos, see #526) needs the live tip, so fast-forward it explicitly
# instead of trusting the image bake. Retry: transient network blips on the
# runner, same rationale as light-check.sh's rubygems-mirror retry.
ff_ok=false
for i in 1 2 3; do
  if cexec 'git -C "$(brew --repo harmonybrew/core)" fetch origin main && \
            git -C "$(brew --repo harmonybrew/core)" reset --hard origin/main'; then
    ff_ok=true
    break
  fi
  [ "$i" = 3 ] && break
  echo "::warning::harmonybrew/core fast-forward attempt $i failed, retrying in 20s"
  sleep 20
done
if [ "$ff_ok" = false ]; then
  echo "::error::failed to fast-forward harmonybrew/core to origin/main after 3 attempts"
  exit 1
fi

# brew bottle --merge --write auto-commits the tap in-container as root
docker exec "$CONTAINER" git config --global --add safe.directory "$TAP_IN_CONTAINER"
docker exec "$CONTAINER" git config --global user.name "github-actions[bot]"
docker exec "$CONTAINER" git config --global user.email "41898282+github-actions[bot]@users.noreply.github.com"

# `brew bump-formula-pr` resolves the tap's remote via Homebrew's own
# GitRepository#origin_url, which calls git with GIT_CONFIG_GLOBAL=/dev/null
# (Utils::Git.no_global_config_env — avoids the user's personal git config
# leaking into brew's internal queries). That env var blanks out the ENTIRE
# global config file, including the safe.directory exception registered
# above two lines up, so git re-detects "dubious ownership" on this
# bind-mounted directory (owned by the host runner's UID, not root) and
# every brew-internal git query on the tap silently returns nil — which is
# what actually caused "does not have a remote repository!" (2026-07-20,
# many hours of debugging). GIT_CONFIG_SYSTEM is NOT blanked by that
# mechanism, so registering the same exception at the system level survives
# it. Use the Git available in the upstream image.
docker exec "$CONTAINER" bash -lc 'mkdir -p "$(git --exec-path)/../../etc"'
docker exec "$CONTAINER" git config --system --add safe.directory "$TAP_IN_CONTAINER"

# Also needed by bump-formula-pr (Homebrew::Bump.create_pr): it resolves the
# tap's default branch via `git symbolic-ref refs/remotes/origin/HEAD`, which
# actions/checkout never sets up (it checks out a specific sha, not a full
# clone) — without it, bump-formula-pr dies with "does not have a default
# branch!". Writing the symref directly (not `git remote set-head`, which
# additionally requires refs/remotes/origin/main to already resolve locally
# — not true for a shallow, non-fetch-depth-0 checkout like autobump.yml's,
# confirmed 2026-07-20) needs no network round-trip and no pre-existing ref,
# since we already know the branch is main. `|| true`: only autobump.yml's
# bump-formula-pr flow needs this; a failure here must never break
# setup-container.sh for the other workflows that share it.
docker exec "$CONTAINER" bash -lc \
  "cd $TAP_IN_CONTAINER && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main" \
  || true

# A third bump-formula-pr blocker (2026-07-20): actions/checkout embeds its
# own ephemeral, limited-permission token as a git http.extraheader on the
# checkout — bump-formula-pr's own `git push` picks that up ahead of
# HOMEBREW_GITHUB_API_TOKEN and gets 403'd as github-actions[bot] (denied
# push access), instead of using the admin BOT_PUSH_TOKEN passed in via env.
# Same fix publish.sh already uses for its own push: drop the extraheader so
# nothing shadows the token Homebrew is actually given. `|| true`: harmless
# no-op for every other workflow that doesn't push from here.
docker exec "$CONTAINER" bash -lc \
  "cd $TAP_IN_CONTAINER && git config --unset-all http.https://github.com/.extraheader" \
  || true

# Harmonybrew silently rejects changed formulae (exit 0) without re-trust.
# MUST run last, after every git-config fix above: `brew trust` persists the
# tap's *current* Tap#reference (which for a custom (non-atomgit) remote IS
# tap.remote, i.e. GitRepository#origin_url — the exact call the
# safe.directory/GIT_CONFIG_GLOBAL dance above fixes). Trusting before that
# fix landed stored a stale fallback reference (name-based, computed while
# tap.remote still resolved nil), which the code path for any formula NOT
# named literally on the command line (Trust.explicitly_allowed? checks
# ARGV — dependencies loaded transitively never appear there) then failed to
# match against the tap's now-correctly-resolved custom-remote identity:
# "Refusing to load formula ... from untrusted tap" for opencode's dependency
# ohos-bst-light, even though opencode itself (named directly in `brew install
# opencode`) loaded fine. Confirmed 2026-07-20 via PR #35: reordering this to
# run after the git fixes resolves it — pure ordering bug, not a new
# mechanism.
cexec "brew trust $TAP"
