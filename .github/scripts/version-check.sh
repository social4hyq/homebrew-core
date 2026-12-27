#!/bin/bash
# Report formulae whose upstream version is newer or whose livecheck failed.
source "$(dirname "$0")/lib.sh"

# Do not pass --newer-only: it filters error/uncheckable entries out of the
# JSON entirely, which previously left the "Not checkable" section empty.
JSON=$(cbrew "livecheck --tap $TAP --json") \
  || { echo "::error::brew livecheck failed"; exit 1; }

OUTDATED=$(jq -r '.[] | select((.status != "skipped") and .version.latest != null and .version.current != .version.latest) | "- \(.formula): \(.version.current) → \(.version.latest)"' <<< "$JSON")
UNCHECKABLE=$(jq -r '.[] | select((.status != "skipped") and (.status == "error" or .version.latest == null)) | "- \(.formula): \(if ((.messages // []) | length) > 0 then (.messages | join("; ")) else "unable to determine upstream version (add a livecheck block?)" end)"' <<< "$JSON")
{
  echo "### version-check"
  if [ -z "$OUTDATED" ] && [ -z "$UNCHECKABLE" ]; then
    echo "All formulae up to date ✅"
  fi
  if [ -n "$OUTDATED" ]; then
    echo "Outdated:"
    echo "$OUTDATED"
  fi
  if [ -n "$UNCHECKABLE" ]; then
    echo "Not checkable:"
    echo "$UNCHECKABLE"
  fi
} | tee -a "$GITHUB_STEP_SUMMARY"
