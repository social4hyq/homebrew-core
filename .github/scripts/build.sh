#!/bin/bash
# Source-build $FORMULA and verify the keg actually installed.
source "$(dirname "$0")/lib.sh"

# The ci-runner image bakes HOMEBREW_OHOS_BOTTLE_BINARY_SIGN=1 by default
# (most formulas want their poured binaries auto-signed), but prebuilt
# static ELF binaries segfault under that auto-sign pass (binary-sign-tool
# corrupts their ELF layout) — this first surfaced 2026-07-20/21 (PR #42,
# stuck on a `brew test` segfault, exit 139) on the retired qemu-aarch64 (a prebuilt
# static ELF whose install() self-signs via ohos-bst-light): the CI-only
# auto-sign pass re-signed it a second time and broke it — confirmed by
# re-downloading + self-signing (once) the same artifact outside CI, which
# ran clean. The mechanism applies to any prebuilt-binary formula.
# claude-code is a runtime-fetch stub (install() only writes a wrapper
# script, no ELF in the bottle at all — see Formula/c/claude-code.rb) so it
# has no odie guard and likely doesn't need this; included anyway since
# it's now autobump-allowlisted too and the unset is a harmless no-op if
# there's genuinely nothing for binary-sign-tool to touch.
# A from-source build is not automatically exempt from this list — what
# matters is the final ELF's shape, not how it got built. A CGO_ENABLED=0 Go
# build (or any other toolchain emitting a static ELF with no PT_INTERP/
# PT_DYNAMIC segment) hits the same corruption.
# zig@0.15 used to be on this list as a prebuilt static ELF, but
# binary-sign-tool signing it (single or double) was verified harmless on
# real hardware — the corruption mode is specific to bun and CGO_ENABLED=0
# Go outputs.
UNSET_SIGN_FORMULAS="claude-code"
ENV_PREFIX=""
if tr ' ' '\n' <<< "$UNSET_SIGN_FORMULAS" | grep -qx "$FORMULA"; then
  ENV_PREFIX="env -u HOMEBREW_OHOS_BOTTLE_BINARY_SIGN "
fi

# The runner image bakes a Homebrew index, and the upstream harmonybrew CDN
# prunes bottles for superseded versions. A stale index therefore resolves a
# dependency to a file that is simply gone: cmake 4.3.4 (404) where 4.4.0_1 is
# what is actually published. That is not the transient 404 the retry below
# covers — it fails identically on every attempt — so refresh the index first.
# Non-fatal: if the refresh itself fails, the baked index may still be good
# enough, and the install below will say so.
#
# `brew update` also "updates" the social4hyq/core tap — which is THIS
# workspace, bind-mounted into the container, sitting at a detached HEAD on
# the PR branch tip (actions/checkout). Harmonybrew's tap update rebases that
# HEAD onto origin/main, leaving local-only ghost commits that were never
# pushed: the bottle write-back then landed on the ghost (2026-08-17..19,
# every opencode@2 PR build) and the publish push to the PR branch was
# rejected as non-fast-forward, then misreported as "force-pushed or
# polluted" by publish.sh's ancestry guard. Restore the checkout ref so the
# bottle commit fast-forwards the PR branch instead. Run as root inside the
# container: brew's rebase left root-owned git state on the bind mount.
CHECKOUT_SHA=$(git rev-parse HEAD)
cbrew "update --quiet" || echo "::warning::brew update failed; continuing with the image's baked index"
if [ "$(git rev-parse HEAD)" != "$CHECKOUT_SHA" ]; then
  echo "::warning::brew update rewrote the tap HEAD; resetting to checkout $CHECKOUT_SHA"
  cexec "git -C $TAP_IN_CONTAINER rebase --quit 2>/dev/null || true"
  cexec "git -C $TAP_IN_CONTAINER reset --hard $CHECKOUT_SHA"
fi

# `brew update` above pulls Homebrew/brew itself, not just the tap, and can
# bump Library/Homebrew/Gemfile.lock's BUNDLED WITH pin ahead of the
# ci-runner image's baked ruby's default bundler gem. Every `brew test`/
# `brew audit` unconditionally calls Utils::GemSetup.install_bundler_gems!,
# which shells out to `bundle install`; on a version mismatch bundler
# self-upgrades and re-execs itself, but that re-exec does not forward
# BUNDLE_GEMFILE, so the re-exec'd process searches for a Gemfile from cwd
# upward, finds none (brew test's cwd is not the Homebrew Library dir), and
# dies with "Could not locate Gemfile" (confirmed 2026-09-24, PR #661: 3/3
# `brew test bun@1.4` reproductions right after this brew update, while
# light-check's `brew audit` in a separate job/container that never calls
# `brew update` passed against the same still-unbumped baked lockfile).
# Installing the latest bundler gem keeps the two in sync so bundler never
# takes that self-upgrade path. --force is required, not cosmetic: ruby ships
# bundler as a default gem, so a plain `gem install bundler` finds its
# binstub already present and refuses with "bundle from bundler conflicts
# with .../bin/bundle" EVERY time, silently falling into the warning branch
# below and never actually installing anything (confirmed 2026-09-25 testing
# locally against the current image — the version-matched image at the time
# masked this, so the original fix looked like it worked but never ran).
# Non-fatal: a rubygems.org blip here just leaves the pre-existing mismatch,
# which is the status quo today.
cexec "gem install bundler --no-document --force" \
  || echo "::warning::gem install bundler failed; brew test/audit may hit the bundler self-upgrade Gemfile bug"

# dotnet: the VMR also packs the NativeAOT toolchain nupkgs
# (Microsoft.DotNet.ILCompiler / runtime.*.Microsoft.DotNet.ILCompiler /
# Microsoft.NETCore.App.Runtime.NativeAOT.*) under artifacts/packages in the
# build stage. brew's sandbox (Sandbox.run -> Mktemp "sandbox") only retains
# that tree when retain_tmp is set, and bottle-build.yml's Collect step runs
# after install — without this the nupkgs are deleted before collection
# (run 46628246203 collected 0 files).
KEEP_TMP=""
if [ "$FORMULA" = "dotnet" ]; then
  KEEP_TMP="--keep-tmp"
fi

# Core bottle regression (2026-12-05): libgit2 1.9.7_2 was poured from a bottle
# built against libllhttp.so.9.4, while the refreshed core index installs
# llhttp 9.5.0. libgit2's RUNPATH is opt/llhttp/lib, which then has no 9.4
# SONAME, so every binary that links libgit2 dies before main:
#   Error loading shared library libllhttp.so.9.4
#   Error relocating .../libgit2.so.1.9.7: llhttp_init: symbol not found
# For cargo this surfaces in cmake's Rust probe as "Rust target
# 'aarch64-unknown-linux-ohos' is not installed or usable" (snow-shot-desktop
# run 47583445039). llhttp 9.5 exports the symbols the 9.4 bottle needs; alias
# the missing SONAME next to the installed library. Once core rebuilds libgit2
# the alias is simply never used; it is skipped when 9.4 already exists.
if ! cexec "brew list --versions llhttp >/dev/null 2>&1"; then
  cbrew "install llhttp" >/dev/null 2>&1 || true
fi
if cexec "brew list --versions llhttp >/dev/null 2>&1"; then
  llhttp_lib=$(cexec "brew --prefix llhttp")/lib
  if ! cexec "test -e $llhttp_lib/libllhttp.so.9.4"; then
    llhttp_real=$(cexec "ls $llhttp_lib/libllhttp.so.9.*.* 2>/dev/null | tail -1")
    if [ -n "$llhttp_real" ]; then
      cexec "ln -s $llhttp_real $llhttp_lib/libllhttp.so.9.4"
      echo "::warning::aliased libllhttp.so.9.4 to $llhttp_real (core libgit2 bottle regression)"
    fi
  fi
fi

# atomgit CDN has transient 404s: retry once after 90s ONLY for transient
# download/network errors; skip retry on deterministic compile/patch errors.
for i in 1 2; do
  if cexec "${ENV_PREFIX}${BREW_ENV} brew install --build-bottle --verbose $KEEP_TMP $TAP/$FORMULA" 2>&1 | tee build.log; then
    break
  fi
  [ "$i" = 2 ] && exit 1
  if ! python3 "$(dirname "$0")/should-retry-build.py" build.log; then
    echo "::error::brew install failed with deterministic build/patch error; skipping retry"
    exit 1
  fi
  echo "::warning::brew install attempt $i failed with transient download/network error, retrying in 90s"
  sleep 90
done

# trust rejections are silent (exit 0); verify the keg actually installed
N=$(cbrew "info --json=v2 $TAP/$FORMULA" | jq -r '.formulae[0].installed | length')
echo "installed_kegs=$N"
[ "$N" -ge 1 ] || { echo "::error::formula not installed (silent trust rejection? check trust/deps)"; exit 1; }
