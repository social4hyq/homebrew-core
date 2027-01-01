#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
mkdir -p Formula/a Patches Resources/alpha-desktop Resources/_shared/retained/v1 Resources/_shared/orphan
touch Resources/_shared/{root,orphan}.cjs Resources/_shared/retained/v1/keep.cjs Resources/_shared/orphan/drop.cjs
touch Resources/alpha-desktop/launcher.cjs
cat > Formula/a/alpha-desktop.rb <<'RUBY'
class AlphaDesktop < Formula
  RESOURCE_FILES = %w[
    Resources/alpha-desktop/launcher.cjs
    Resources/_shared/root.cjs
    Resources/_shared/retained/v1/keep.cjs
  ].freeze

  def install
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }
    cp tap_root/"Resources/_shared/retained/v1/keep.cjs", pkgshare
  end
end
RUBY

python3 "$scripts/check-hap-formulae.py" --root .
export DRY_RUN=1 GITHUB_STEP_SUMMARY="$scratch/summary"
bash "$scripts/remove-unused-patches.sh"
grep -F 'Resources/_shared/orphan.cjs' "$GITHUB_STEP_SUMMARY"
grep -F 'Resources/_shared/orphan/drop.cjs' "$GITHUB_STEP_SUMMARY"
if grep -E 'root.cjs|retained/v1/keep.cjs' "$GITHUB_STEP_SUMMARY"; then
  echo 'Shared consumers were marked for cleanup' >&2
  exit 1
fi

sed -i '/^    Resources\/_shared\/retained\/v1\/keep.cjs$/d' Formula/a/alpha-desktop.rb
if python3 "$scripts/check-hap-formulae.py" --root . > check.log; then
  echo "shared resource assembly with an incomplete manifest passed unexpectedly" >&2
  exit 1
fi
grep -F 'is used by the formula but is not listed' check.log

# A patch directory referenced through a Ruby path variable must not be
# reported for cleanup, while a truly unreferenced patch still is.
mkdir -p Patches/beta Patches/truly-orphan
touch Patches/beta/0001-keep.patch Patches/truly-orphan/drop.patch
cat > Formula/a/alpha-desktop.rb <<'RUBY'
class AlphaDesktop < Formula
  RESOURCE_FILES = %w[
    Resources/alpha-desktop/launcher.cjs
    Resources/_shared/root.cjs
    Resources/_shared/retained/v1/keep.cjs
  ].freeze

  def install
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }
    cp tap_root/"Resources/_shared/retained/v1/keep.cjs", pkgshare
    patch_dir = Pathname(File.expand_path("../../Patches/beta", __dir__))
    system "patch", "-p1", "-d", ".", "-i", patch_dir/"0001-keep.patch"
  end
end
RUBY
python3 "$scripts/check-hap-formulae.py" --root .
DRY_RUN=1 GITHUB_STEP_SUMMARY="$scratch/summary2" bash "$scripts/remove-unused-patches.sh"
grep -F 'Patches/truly-orphan/drop.patch' "$scratch/summary2"
if grep -F 'Patches/beta/0001-keep.patch' "$scratch/summary2"; then
  echo 'A dynamically referenced patch directory was marked for cleanup' >&2
  exit 1
fi
