#!/bin/bash
# brew test gate: blocking when UPLOAD=true, warning otherwise.
source "$(dirname "$0")/lib.sh"

# `timeout` around the docker exec itself (not just cbrew's inner command):
# a formula's test binary hanging (observed 2026-07-20, grok-build 0.2.106 —
# `grok --version` never returned inside brew's own Mktemp test sandbox, no
# root cause confirmed) would otherwise stall this step for the whole job
# timeout instead of failing fast with a diagnosable message.
#
# dotnet needs a bigger budget: its test block builds a sample app, restores
# docfx, and (since the NativeAOT keg staging) runs an offline PublishAot
# restore plus the keg ilc smoke test — legitimately past 180s (run
# 46885467938 timed out with every assertion passing).
TEST_TIMEOUT=180
[ "$FORMULA" = "dotnet" ] && TEST_TIMEOUT=600
if timeout "$TEST_TIMEOUT" docker exec "$CONTAINER" bash -lc "$BREW_ENV brew test $FORMULA"; then
  echo "brew test passed"
elif [ "$UPLOAD" = "true" ]; then
  echo "::error::brew test $FORMULA failed or timed out after ${TEST_TIMEOUT}s, refusing to publish. Fix the formula's test block first"
  exit 1
else
  echo "::warning::brew test $FORMULA failed or timed out after ${TEST_TIMEOUT}s (non-blocking with upload=false; blocks publishing)"
fi
