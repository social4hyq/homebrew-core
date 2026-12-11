#!/bin/sh
set -eu

prefix=$1
tmp_root=$2
output=$3
formula="$prefix/opt/claude-code.latest"
work=$(mktemp -d "$tmp_root/claude-side-load.XXXXXX")
pending=""
trap 'rm -rf "$work"; [ -z "$pending" ] || rm -f "$pending"' EXIT

cp "$formula/libexec/package.json" "$formula/libexec/pnpm-lock.yaml" \
  "$formula/libexec/pnpm-workspace.yaml" "$work/"
cd "$work"
"$prefix/opt/pnpm/bin/pnpm" install --frozen-lockfile \
  --os=linux --cpu=arm64 --libc=musl --ignore-scripts --store-dir "$work/store"

source="$work/node_modules/@anthropic-ai/claude-code-linux-arm64-musl/claude"
[ -f "$source" ] || { echo "Claude Code package did not produce its CLI" >&2; exit 1; }
mkdir -p "$(dirname "$output")"
pending=$(mktemp "$(dirname "$output")/.claude.XXXXXX")
cp "$source" "$pending"
"$prefix/opt/ohos-selfsign/bin/selfsign" "$pending"
chmod 0755 "$pending"
mv -f "$pending" "$output"
pending=""
