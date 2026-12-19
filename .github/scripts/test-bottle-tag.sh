#!/bin/bash
# Unit tests for parse_max_release_revision in bottle.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=bottle.sh
source "$SCRIPT_DIR/bottle.sh"

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" != "$actual" ]; then
    echo "FAIL: $name (expected '$expected', got '$actual')" >&2
    exit 1
  fi
  echo "ok - $name ($actual)"
}

got_empty=$(parse_max_release_revision "antigravity-cli-v1.6.1" <<< "")
assert_eq "empty ls-remote output" "0" "$got_empty"

got_numeric=$(parse_max_release_revision "snow-shot-desktop-v1.9.0" <<'EOF'
1111111111111111111111111111111111111111	refs/tags/snow-shot-desktop-v1.9.0-r1
2222222222222222222222222222222222222222	refs/tags/snow-shot-desktop-v1.9.0-r2
3333333333333333333333333333333333333333	refs/tags/snow-shot-desktop-v1.9.0-r10
4444444444444444444444444444444444444444	refs/tags/snow-shot-desktop-v1.9.0-r10^{}
5555555555555555555555555555555555555555	refs/tags/snow-shot-desktop-v1.9.0-r9^{}
6666666666666666666666666666666666666666	refs/tags/other-formula-v1.9.0-r99
7777777777777777777777777777777777777777	refs/tags/snow-shot-desktop-v1.9.0-r2-extra
EOF
)
assert_eq "numeric sort + peeled tags + prefix isolation" "10" "$got_numeric"

got_peeled_only=$(parse_max_release_revision "claude-code-v2.1.352" <<'EOF'
aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa	refs/tags/claude-code-v2.1.352-r3
bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb	refs/tags/claude-code-v2.1.352-r3^{}
EOF
)
assert_eq "single annotated tag" "3" "$got_peeled_only"
