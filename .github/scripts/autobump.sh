#!/bin/bash
# Open a bump-formula-pr for each $ALLOWLIST formula with a newer upstream
# livecheck version (optionally narrowed to $ONLY_FORMULA).
#
# `brew bump-formula-pr` does the valuable part (resolve the new version,
# fetch the release to compute its checksum, edit the formula, commit).
# Use its local-only mode so patch application can be probed against that
# commit. A probe failure is advisory: it is logged, but the branch and PR
# are still opened so pr-validate remains the authoritative build/test gate.
#
# Uses GITHUB_TOKEN (github-actions[bot]), not a personal PAT: this only
# ever pushes a fresh bump-<formula>-<version> branch and opens/labels a PR
# against it, neither of which needs the ruleset-bypass admin PAT that
# pushing bottle commits directly to protected main requires (see
# publish.sh). Needs repo setting "Allow GitHub Actions to create and
# approve pull requests" (can_approve_pull_request_reviews) enabled —
# flipped on 2026-07-21, previously this whole script ran as social4hyq's
# personal account instead of a bot identity (spotted by comparing PR
# authorship against Homebrew/homebrew-core's BrewTestBot-authored PRs).
source "$(dirname "$0")/lib.sh"

: "${ALLOWLIST:?ALLOWLIST env var required (space-separated formula names)}"
: "${GITHUB_TOKEN:?GITHUB_TOKEN env var required}"

# Retry: livecheck exits 1 (silently, in --json mode — the error only lands in
# the JSON as a per-formula status) when a livecheck URL returns 200 with a
# non-JSON body (observed 2026-08-23: a Cloudflare/npm interstitial during the
# scheduled run; the retry 17min later was clean). Fetch failures that surface
# as HTTP errors don't set Homebrew.failed (exit 0 + error status) — only the
# strategy-block exceptions (JSON.parse on a 200) do.
# Dump per-formula error statuses from the captured JSON. The $() capture
# holds stdout even on exit 1, and that JSON names the failing formula +
# reason. 2026-09-16: called on EVERY failed attempt, not just the last one —
# after the HOMEBREW_GITHUB_API_TOKEN fix (PR #603) attempt 1 of the
# verification run still failed while attempt 2 passed, and with errors only
# dumped on final failure there was no way to tell which formula/what error
# the recovered-from attempt had hit.
dump_livecheck_errors() {
  if [ -n "$JSON" ] && ERRORS=$(jq -r '.[] | select(.status == "error") | "\(.formula): \(.messages | join("; "))"' <<< "$JSON" 2>/dev/null) && [ -n "$ERRORS" ]; then
    echo "$ERRORS"
  else
    echo "(no parseable JSON captured — stdout was empty or not JSON; likely a brew-level failure, not a livecheck strategy error)"
  fi
}

JSON=""
for attempt in 1 2 3; do
  if JSON=$(docker exec -e HOMEBREW_GITHUB_API_TOKEN="${HOMEBREW_GITHUB_API_TOKEN:-$GITHUB_TOKEN}" "$CONTAINER" bash -lc \
    "$BREW_ENV brew livecheck --tap $TAP --json --newer-only"); then
    break
  fi
  echo "::warning::brew livecheck failed (attempt $attempt/3):"
  dump_livecheck_errors
  if [ "$attempt" = 3 ]; then
    echo "::error::brew livecheck failed after 3 attempts; per-formula errors from the last attempt:"
    dump_livecheck_errors
    exit 1
  fi
  sleep 30
done

CUSTOM_DISCOVER="qt-ohos-sdk warp-desktop warp-tui dotnet dotnet@11"

mapfile -t CANDIDATES < <(
  jq -r --arg allow "$ALLOWLIST" --arg custom "$CUSTOM_DISCOVER" --arg only "${ONLY_FORMULA:-}" '
    ($allow | split(" ")) as $allow
    | ($custom | split(" ")) as $custom
    | .[] | select(.version.latest != null)
    | select(.formula as $f | ($allow | index($f)) and (($custom | index($f)) | not))
    | select($only == "" or .formula == $only)
    | "\(.formula)\t\(.version.latest)\t\(.version.current // "")"
  ' <<< "$JSON"
)

while IFS= read -r custom_line; do
  [ -n "$custom_line" ] && CANDIDATES+=("$custom_line")
done < <(python3 "$(dirname "$0")/autobump_custom.py" discover --allowlist "$ALLOWLIST" --only "${ONLY_FORMULA:-}")

echo "### autobump" >> "$GITHUB_STEP_SUMMARY"

if [ "${#CANDIDATES[@]}" -eq 0 ]; then
  echo "No allowlisted formula has a newer upstream version." >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

tap_git() { docker exec "$CONTAINER" git -C "$TAP_IN_CONTAINER" "$@"; }

publish_checked_branch() {
  local existing remote_ref="refs/heads/$BRANCH"
  existing=$(gh pr list --repo social4hyq/homebrew-core --head "$BRANCH" --state open --json url --jq '.[0].url // empty') || return 1
  if [ -n "$existing" ]; then
    echo "- ⏭️ $FORMULA $LATEST: PR already open: $existing" >> "$GITHUB_STEP_SUMMARY"
    return 1
  fi

  # Patch application is probed for log context only; a failure must not block
  # the PR. pr-validate builds from source and is the authoritative gate.
  if ! timeout 240 docker exec "$CONTAINER" bash -lc \
    "$BREW_ENV brew ruby '$TAP_IN_CONTAINER/.github/scripts/autobump-patch-preflight.rb' '$TAP/$FORMULA'"; then
    echo "::warning::$FORMULA $LATEST: patch preflight failed; opening PR for CI validation"
    echo "- ⚠️ $FORMULA $LATEST: patch preflight failed; PR opened for CI validation" >> "$GITHUB_STEP_SUMMARY"
  fi

  # Keep credentials scoped to tap operations; patch downloads can use
  # GitHub URLs outside this repository.
  # actions/checkout configures origin without a `.git` suffix. Match that
  # exact repository prefix so scoped credentials apply to push and fetch.
  # --force (not --force-with-lease="$remote_ref:" which demands an absent
  # branch): the open-PR guard above already refuses branches with an open
  # PR, so an existing remote branch is leftover from a closed/merged PR and
  # must be replaced rather than rejected with "stale info" forever.
  local auth_url="https://x-access-token:${GITHUB_TOKEN}@github.com/social4hyq/homebrew-core"
  if timeout 120 docker exec "$CONTAINER" git -C "$TAP_IN_CONTAINER" \
    -c "url.$auth_url.insteadOf=https://github.com/social4hyq/homebrew-core" \
    push --force origin "HEAD:$remote_ref"; then
    return 0
  fi

  # Recover if a previous run pushed this candidate but failed to open its
  # PR. An existing branch with other content must get its own review.
  if timeout 120 docker exec "$CONTAINER" git -C "$TAP_IN_CONTAINER" \
    -c "url.$auth_url.insteadOf=https://github.com/social4hyq/homebrew-core" \
    fetch --no-tags origin "$remote_ref" && tap_git diff --quiet HEAD FETCH_HEAD; then
    return 0
  fi
  echo "::warning::$FORMULA $LATEST: push failed or existing branch differs"
  echo "- ⚠️ $FORMULA $LATEST: could not publish the checked branch" >> "$GITHUB_STEP_SUMMARY"
  return 1
}

close_superseded_prs() {
  local formula="$1" new_pr="$2" prs_json old_pr
  prs_json=$(gh pr list --repo social4hyq/homebrew-core --state open \
    --label bump-formula-pr --limit 100 --json number,headRefName 2>/dev/null || echo "[]")
  while IFS= read -r old_pr; do
    [ -n "$old_pr" ] || continue
    echo "::notice::closing superseded PR #$old_pr (replaced by #$new_pr for $formula)"
    gh pr close "$old_pr" --repo social4hyq/homebrew-core \
      --comment "Superseded by #$new_pr." --delete-branch \
      || echo "::warning::failed to close superseded PR #$old_pr"
  done < <(python3 "$(dirname "$0")/autobump_custom.py" superseded-prs "$formula" "$new_pr" --open-prs-json "$prs_json" || true)
}

open_or_update_tracking_issue() {
  local pfx="$1" title="$2" body="$3"
  local existing_num issue_out
  existing_num=$(gh issue list --repo social4hyq/homebrew-core --state open --limit 100 \
    --json number,title --jq --arg pfx "$pfx" \
    '[.[] | select(.title | startswith($pfx))][0].number // empty' 2>/dev/null || true)
  if [ -n "$existing_num" ]; then
    gh issue edit "$existing_num" --repo social4hyq/homebrew-core --title "$title" --body "$body" >/dev/null 2>&1 || true
    echo "https://github.com/social4hyq/homebrew-core/issues/$existing_num"
    return 0
  fi

  issue_out=$(gh issue create --repo social4hyq/homebrew-core --title "$title" --body "$body" --label upgrade-needed 2>&1 || \
    gh issue create --repo social4hyq/homebrew-core --title "$title" --body "$body" 2>&1 || true)
  if [[ "$issue_out" != https://github.com/* ]]; then
    echo "::warning::could not create tracking issue ($title): $issue_out" >&2
    issue_out=""
  fi
  printf '%s\n' "$issue_out"
}

open_or_update_upgrade_issue() {
  local formula="$1" current="$2" latest="$3" patch_count="$4"
  local title="Upgrade $formula to $latest (major/minor bump requires patch rebase)"
  local body
  body=$(cat <<EOF
Upstream released \`$formula\` **$latest** (currently packaged: \`$current\`).

This formula currently maintains **$patch_count** OHOS patches under \`Patches/$formula/\`. Major/minor bumps for heavily patched formulae require manual patch rebasing and single-pass compilation verification before opening a PR:

\`\`\`bash
python3 scripts/patch-queue.py import --source <old-tarball> --patches Patches/$formula/ohos --worktree /tmp/${formula}-pq
python3 scripts/patch-queue.py rebase --worktree /tmp/${formula}-pq --new-source <new-tarball>
# resolve conflicts + local ninja -k 0 check, then:
python3 scripts/patch-queue.py export --worktree /tmp/${formula}-pq --out Patches/$formula/ohos
python3 .github/scripts/check-patch-context.py Patches/$formula
\`\`\`

To bypass this guard and open an automated PR anyway, manually dispatch \`autobump.yml\` with \`formula=$formula\`.
EOF
)
  open_or_update_tracking_issue "Upgrade $formula to " "$title" "$body"
}

CANDIDATE_FORMULAE=$(printf '%s\n' "${CANDIDATES[@]}" | cut -f1 | paste -sd' ' -)
OPEN_BUMP_BRANCHES=$(gh pr list --repo social4hyq/homebrew-core --state open \
  --label bump-formula-pr --limit 100 --json headRefName --jq '[.[].headRefName] | join(" ")' 2>/dev/null || true)

for line in "${CANDIDATES[@]}"; do
  FORMULA=$(cut -f1 <<< "$line")
  LATEST=$(cut -f2 <<< "$line")
  CURRENT=$(cut -f3 <<< "$line")
  echo "== $FORMULA -> $LATEST =="

  POLICY_ARGS=("$FORMULA" "$CURRENT" "$LATEST")
  [ -n "${ONLY_FORMULA:-}" ] && POLICY_ARGS+=("--force")
  POLICY_JSON=""
  POLICY_RC=0
  POLICY_JSON=$(python3 "$(dirname "$0")/autobump_custom.py" check-bump-policy "${POLICY_ARGS[@]}") || POLICY_RC=$?
  if [ "$POLICY_RC" -eq 3 ]; then
    PATCH_COUNT=$(jq -r '.patch_count' <<< "$POLICY_JSON")
    RESOLVED_CUR=$(jq -r '.current' <<< "$POLICY_JSON")
    ISSUE_URL=$(open_or_update_upgrade_issue "$FORMULA" "$RESOLVED_CUR" "$LATEST" "$PATCH_COUNT")
    echo "::notice::$FORMULA $RESOLVED_CUR -> $LATEST requires manual patch rebase ($PATCH_COUNT patches): ${ISSUE_URL:-issue creation failed}"
    echo "- 📋 $FORMULA $RESOLVED_CUR → $LATEST: heavy-patch major/minor bump ($PATCH_COUNT patches), tracked via ${ISSUE_URL:-issue}" >> "$GITHUB_STEP_SUMMARY"
    continue
  elif [ "$POLICY_RC" -ne 0 ]; then
    echo "::warning::$FORMULA $LATEST: bump policy check failed (exit $POLICY_RC), proceeding anyway"
  fi

  BLOCKING_DEPS=""
  DEP_RC=0
  BLOCKING_DEPS=$(python3 "$(dirname "$0")/autobump_custom.py" check-deps "$FORMULA" \
    --candidates "$CANDIDATE_FORMULAE" --open-branches "$OPEN_BUMP_BRANCHES") || DEP_RC=$?
  if [ "$DEP_RC" -eq 2 ]; then
    echo "::notice::$FORMULA $LATEST: waiting on dependency ($BLOCKING_DEPS)"
    echo "- ⏳ $FORMULA $LATEST: waiting on dependency ($BLOCKING_DEPS)" >> "$GITHUB_STEP_SUMMARY"
    continue
  elif [ "$DEP_RC" -ne 0 ]; then
    echo "::warning::$FORMULA $LATEST: dependency check failed (exit $DEP_RC), proceeding anyway"
  fi

  # Every iteration must branch off main, not whatever branch the previous
  # formula left behind: bump-formula-pr (and the custom git-revision path
  # below) starts from the current branch, so without this the
  # 2nd/3rd formula's bump branch inherits the 1st's commits and its PR spans
  # multiple formulae (observed 2026-07-31: PR #119/#120 both carried
  # ohos-opencode's bump commit). A previous pin-sync failure can leave
  # tracked resource files modified after the formula commit, so restore the
  # container checkout before starting each candidate.
  docker exec "$CONTAINER" bash -lc \
    "cd \"$TAP_IN_CONTAINER\" && git checkout -q main && git reset --hard -q main && git clean -fdq"

  case "$FORMULA" in
    antigravity-cli|antigravity-desktop|zed-desktop|rscode-desktop|avalonia-openharmony|ghostty-desktop|libghostty-vt|qt-ohos-sdk|warp-desktop|warp-tui|dotnet|dotnet@11|opencv|snow-shot-opencv|genoffice-desktop|opencode-desktop)
      CUSTOM_META=""
      CUSTOM_RC=0
      CUSTOM_META=$(python3 "$(dirname "$0")/autobump_custom.py" update "$FORMULA" "$LATEST") || CUSTOM_RC=$?
      if [ "$CUSTOM_RC" -eq 2 ]; then
        echo "::warning::$FORMULA $LATEST: skipped by custom updater"
        echo "- ⏭️ $FORMULA $LATEST: skipped by custom updater" >> "$GITHUB_STEP_SUMMARY"
        tap_git restore --source=HEAD --staged --worktree -- .
        continue
      elif [ "$CUSTOM_RC" -ne 0 ]; then
        echo "::error::$FORMULA $LATEST: custom updater failed (exit $CUSTOM_RC)"
        echo "- ❌ $FORMULA $LATEST: custom updater failed" >> "$GITHUB_STEP_SUMMARY"
        tap_git restore --source=HEAD --staged --worktree -- .
        continue
      fi

      BRANCH=$(jq -r '.branch' <<< "$CUSTOM_META")
      PR_TITLE=$(jq -r '.title' <<< "$CUSTOM_META")
      COMMIT_MSG=$(jq -r '.commit_msg' <<< "$CUSTOM_META")
      PR_BODY=$(jq -r '.pr_body' <<< "$CUSTOM_META")
      FORMULA_REL=$(jq -r '.formula_path' <<< "$CUSTOM_META")
      FORMULA_IN_CONTAINER="$TAP_IN_CONTAINER/$FORMULA_REL"

      if docker exec "$CONTAINER" grep -q 'VERSION_PINS = %w' "$FORMULA_IN_CONTAINER"; then
        if ! docker exec "$CONTAINER" bash -lc "
          set -euo pipefail
          cd \"$TAP_IN_CONTAINER\"
          python3 .github/scripts/sync-version-pin.py \"${FORMULA_IN_CONTAINER}\"
        "; then
          echo "::error::$FORMULA: failed to synchronize the version pins"
          echo "- ❌ $FORMULA $LATEST: version pin sync failed" >> "$GITHUB_STEP_SUMMARY"
          tap_git restore --source=HEAD --staged --worktree -- .
          continue
        fi
      fi

      if ! tap_git checkout -b "$BRANCH" || ! tap_git add "$FORMULA_IN_CONTAINER" || \
         ! (tap_git diff --quiet -- "Resources/$FORMULA" 2>/dev/null || tap_git add "Resources/$FORMULA") || \
         ! tap_git commit -m "$COMMIT_MSG"; then
        echo "::error::$FORMULA: could not commit the custom candidate"
        tap_git restore --source=HEAD --staged --worktree -- .
        continue
      fi
      publish_checked_branch || continue

      PR_URL=$(gh pr create --repo social4hyq/homebrew-core \
        --head "$BRANCH" --base main \
        --title "$PR_TITLE" \
        --body "$PR_BODY") \
        || { echo "::error::$FORMULA: gh pr create failed after a successful push"; echo "- ❌ $FORMULA $LATEST: push OK, gh pr create failed" >> "$GITHUB_STEP_SUMMARY"; continue; }

      PR_NUM="${PR_URL##*/}"
      gh pr edit "$PR_NUM" --repo social4hyq/homebrew-core --add-label bump-formula-pr
      close_superseded_prs "$FORMULA" "$PR_NUM"
      echo "- ✅ $FORMULA $LATEST: $PR_URL" >> "$GITHUB_STEP_SUMMARY"
      continue
      ;;
  esac

  # vite-plus: a tag-tarball formula (bump-formula-pr-shaped url/sha256) that
  # also carries version-locked git pins — rolldown/vite (from the tag's
  # packages/tools/.upstream-versions.json, same source as their livecheck
  # blocks) and vite-task-src (the `rev` of the tag's Cargo.toml vite-task git
  # deps, which Patches/vite-plus/0003-0005 are generated against). The
  # git-revision detection below would also match it (resource `revision:`
  # lines), and bump-formula-pr would leave the pins stale, so sync everything
  # here, then preflight the resulting source and patched resource pins.
  if [ "$FORMULA" = vite-plus ]; then
    FORMULA_PATH=$(docker exec "$CONTAINER" bash -lc \
      "ls \"$TAP_IN_CONTAINER\"/Formula/*/\"$FORMULA\".rb 2>/dev/null | head -1")
    OLD_VERSION=$(docker exec "$CONTAINER" grep -oE 'refs/tags/v[0-9][^"]*\.tar\.gz' "$FORMULA_PATH" | head -1 | sed -E 's|refs/tags/v||; s|\.tar\.gz$||' || true)
    if [ -z "$FORMULA_PATH" ] || [ -z "$OLD_VERSION" ]; then
      echo "::error::$FORMULA: formula or tag-tarball url not found"
      echo "- ❌ $FORMULA: formula/url not found" >> "$GITHUB_STEP_SUMMARY"
      continue
    fi
    if [ "$OLD_VERSION" = "$LATEST" ]; then
      echo "- ⏭️ $FORMULA: already at $LATEST" >> "$GITHUB_STEP_SUMMARY"
      continue
    fi
    RAW="https://raw.githubusercontent.com/voidzero-dev/vite-plus/refs/tags/v$LATEST"
    NEW_SHA256=$(curl -fsSL "https://github.com/voidzero-dev/vite-plus/archive/refs/tags/v$LATEST.tar.gz" 2>/dev/null | sha256sum | cut -d' ' -f1 || true)
    UPSTREAM_JSON=$(curl -fsSL "$RAW/packages/tools/.upstream-versions.json" 2>/dev/null || true)
    NEW_ROLLDOWN=$(jq -r '.rolldown.hash // empty' <<< "$UPSTREAM_JSON" 2>/dev/null || true)
    NEW_VITE=$(jq -r '.vite.hash // empty' <<< "$UPSTREAM_JSON" 2>/dev/null || true)
    NEW_OXC_NODE=$(jq -r '."oxc-node".hash // empty' <<< "$UPSTREAM_JSON" 2>/dev/null || true)
    FSPY_LINE=$(curl -fsSL "$RAW/Cargo.toml" 2>/dev/null \
      | grep -E '^fspy = \{ git = "https://github.com/voidzero-dev/vite-task\.git"' | head -1 || true)
    NEW_TASK=$(grep -oE 'rev = "[0-9a-f]{40}"' <<< "$FSPY_LINE" | grep -oE '[0-9a-f]{40}' | head -1 || true)
    if [ -z "$NEW_TASK" ]; then
      TASK_TAG=$(sed -nE 's/.*tag = "([^"]+)".*/\1/p' <<< "$FSPY_LINE" | head -1 || true)
      if [ -n "$TASK_TAG" ]; then
        TASK_REFS=$(git ls-remote "https://github.com/voidzero-dev/vite-task.git" \
          "refs/tags/$TASK_TAG^{}" "refs/tags/$TASK_TAG" 2>/dev/null || true)
        NEW_TASK=$(awk '$2 ~ /\^\{\}$/ {print $1; exit}' <<< "$TASK_REFS")
        if [ -z "$NEW_TASK" ]; then
          NEW_TASK=$(awk -v ref="refs/tags/$TASK_TAG" '$2 == ref {print $1; exit}' <<< "$TASK_REFS")
        fi
      fi
    fi
    for v in "$NEW_SHA256" "$NEW_ROLLDOWN" "$NEW_VITE" "$NEW_OXC_NODE" "$NEW_TASK"; do
      if ! [[ "$v" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
        echo "::error::$FORMULA: could not resolve every pin for v$LATEST (sha256='$NEW_SHA256' rolldown='$NEW_ROLLDOWN' vite='$NEW_VITE' oxc-node='$NEW_OXC_NODE' vite-task='$NEW_TASK')"
        echo "- ❌ $FORMULA $LATEST: pin resolution failed" >> "$GITHUB_STEP_SUMMARY"
        continue 2
      fi
    done
    old_pin() {
      docker exec "$CONTAINER" bash -lc "grep -A3 'resource \"$1\"' \"$FORMULA_PATH\" | grep -oE '[0-9a-f]{40}' | head -1"
    }
    OLD_SHA256=$(docker exec "$CONTAINER" grep -m1 -oE '^  sha256 "[0-9a-f]{64}"' "$FORMULA_PATH" | grep -oE '[0-9a-f]{64}')
    OLD_ROLLDOWN=$(old_pin rolldown)
    OLD_VITE=$(old_pin vite)
    OLD_OXC_NODE=$(old_pin oxc-node)
    OLD_TASK=$(old_pin vite-task-src)
    BRANCH="bump-${FORMULA}-${LATEST}"
    echo "$FORMULA $OLD_VERSION -> $LATEST; rolldown $OLD_ROLLDOWN -> $NEW_ROLLDOWN; vite $OLD_VITE -> $NEW_VITE; oxc-node $OLD_OXC_NODE -> $NEW_OXC_NODE; vite-task $OLD_TASK -> $NEW_TASK"
    if ! docker exec "$CONTAINER" bash -lc "
      set -euo pipefail
      sed -i 's|refs/tags/v$OLD_VERSION.tar.gz|refs/tags/v$LATEST.tar.gz|' \"$FORMULA_PATH\"
      sed -i 's/$OLD_SHA256/$NEW_SHA256/' \"$FORMULA_PATH\"
      sed -i 's/$OLD_ROLLDOWN/$NEW_ROLLDOWN/g; s/$OLD_VITE/$NEW_VITE/g; s/$OLD_OXC_NODE/$NEW_OXC_NODE/g; s/$OLD_TASK/$NEW_TASK/g' \"$FORMULA_PATH\"
      sed -i '/^  revision [0-9][0-9]*\$/d' \"$FORMULA_PATH\"
      grep -q 'refs/tags/v$LATEST.tar.gz' \"$FORMULA_PATH\"
      grep -q '^  sha256 \"$NEW_SHA256\"' \"$FORMULA_PATH\"
      grep -q '$NEW_ROLLDOWN' \"$FORMULA_PATH\"
      grep -q '$NEW_VITE' \"$FORMULA_PATH\"
      grep -q '$NEW_OXC_NODE' \"$FORMULA_PATH\"
      grep -q '$NEW_TASK' \"$FORMULA_PATH\"
    "; then
      echo "::error::$FORMULA: formula edit/verify failed"
      echo "- ❌ $FORMULA: formula edit failed" >> "$GITHUB_STEP_SUMMARY"
      tap_git restore --source=HEAD --worktree -- "$FORMULA_PATH"
      continue
    fi
    if ! tap_git checkout -b "$BRANCH" || ! tap_git add "$FORMULA_PATH" || \
       ! tap_git commit -m "$FORMULA: update to $LATEST"; then
      echo "::error::$FORMULA: could not commit the candidate"
      tap_git restore --source=HEAD --staged --worktree -- "$FORMULA_PATH"
      continue
    fi
    publish_checked_branch || continue
    PR_URL=$(gh pr create --repo social4hyq/homebrew-core \
      --head "$BRANCH" --base main \
      --title "$FORMULA $LATEST" \
      --body "Automated version bump ($FORMULA $LATEST). Custom autobump path: tag tarball url/sha256 plus the rolldown, vite, oxc-node and vite-task pins resolved from the tag's .upstream-versions.json and Cargo.toml; brew revision dropped. Patch preflight is advisory; pr-validate is the build gate.") \
      || { echo "::error::$FORMULA: gh pr create failed after a successful push"; echo "- ❌ $FORMULA $LATEST: push OK, gh pr create failed" >> "$GITHUB_STEP_SUMMARY"; continue; }
    PR_NUM="${PR_URL##*/}"
    gh pr edit "$PR_NUM" --repo social4hyq/homebrew-core --add-label bump-formula-pr
    close_superseded_prs "$FORMULA" "$PR_NUM"
    echo "- ✅ $FORMULA $LATEST: $PR_URL" >> "$GITHUB_STEP_SUMMARY"
    continue
  fi

  case "$FORMULA" in
    herdr-app-desktop|herdr-core)
      # The Ghostty resource and its patch are tied to the upstream submodule
      # commit. herdr-app-desktop follows herdrdev/herdr-app; herdr-core follows
      # herdrdev/herdr-core.
      HERDR_REPO=herdr-core
      if [[ "$FORMULA" == herdr-app-desktop ]]; then
        HERDR_REPO=herdr-app
      fi
      GHOSTTY=$(gh api "repos/herdrdev/$HERDR_REPO/git/trees/v$LATEST?recursive=1" \
        --jq '.tree[] | select(.path == "vendor/ghostty" and .mode == "160000") | .sha' || true)
      if [[ ! "$GHOSTTY" =~ ^[a-f0-9]{40}$ ]] || ! docker exec "$CONTAINER" grep -Fq \
        "https://github.com/ghostty-org/ghostty/archive/$GHOSTTY.tar.gz" "$TAP_IN_CONTAINER/Formula/h/$FORMULA.rb"; then
        GHOSTTY_BODY="Upstream \`$FORMULA\` **v$LATEST** points \`vendor/ghostty\` to \`${GHOSTTY:-unresolved}\`, which does not match the Ghostty archive pin in \`Formula/h/$FORMULA.rb\`.

Autobump skipped this release so Ghostty-specific patches are not applied to an incompatible commit. Update the Ghostty resource URL/sha256 and rebase the matching patch before bumping \`$FORMULA\` to \`$LATEST\`."
        ISSUE_URL=$(open_or_update_tracking_issue \
          "Update $formula Ghostty pin for" \
          "Update $formula Ghostty submodule pin for v$LATEST" \
          "$GHOSTTY_BODY" || true)
        echo "::notice::$FORMULA $LATEST: Ghostty submodule pin mismatch, tracked via ${ISSUE_URL:-tracking issue}"
        echo "- ⏭️ $FORMULA $LATEST: update the Ghostty submodule pin and patch manually (${ISSUE_URL:-see warning})" >> "$GITHUB_STEP_SUMMARY"
        continue
      fi
      ;;
  esac

  # Git-revision formulae (stable url is a .git URL with a `revision:` pin,
  # bun.rb pattern) can't use bump-formula-pr: its version comparison
  # (bump-formula-pr.rb: 302-314) hard-rejects "new version == old version"
  # with no --force escape, and a fixed-version bump never changes the
  # version. So we bump these ourselves — commit, push, open the PR — same
  # ci-passed/bump-formula-pr labels + automerge path as a bump-formula-pr PR.
  #
  # Two sub-schemes, keyed on what livecheck reports:
  #   a) a 40-hex commit sha (fixed version + commit-sha livecheck, e.g.
  #      bun.rb): bump the git revision pin + increment the brew `revision N`
  #      (effective version advances <ver>_N, which is what drives the
  #      new-bottle pipeline in pr-validate).
  #   b) a release version (opencode: livecheck follows upstream git tags
  #      `v2.*` on the repo the formula clones): resolve the exact commit the
  #      tag points at (peeled ref for annotated tags), then bump `version` +
  #      the pin and drop any brew `revision` stanza (Homebrew convention:
  #      revision resets on version change). Deterministic — the old
  #      beta-channel scheme mapped an npm publish timestamp back to a branch
  #      tip, which could miss the release commit when upstream tags minutes
  #      after publishing (seen 2026-09-17: 2.0.7 published 19:26Z, tagged
  #      19:29Z). Also immune to the npm side of upstream's package move
  #      (@opencode-ai/cli → @opencode/cli, 2026-09-07..12): we follow git
  #      tags, which kept their v2.* naming across the move. zcode is the same
  #      sub-scheme with a different version→git mapping: upstream publishes no
  #      tags at all (the version lives in package.json on main), so the pin is
  #      main's tip, re-checked against package.json at that commit below.
  #
  # Also defends against a livecheck quirk: for a sha-scheme formula the
  # commit SHA always sorts above the version string, so `--newer-only` keeps
  # reporting it as outdated even when the pin is already at HEAD — compare
  # the actual pin (sha scheme) / formula version (npm scheme) instead.
  FORMULA_PATH=$(docker exec "$CONTAINER" bash -lc \
    "ls \"$TAP_IN_CONTAINER\"/Formula/*/\"$FORMULA\".rb 2>/dev/null | head -1")
  # Two separate line-based greps, not one `url .*\.git.*revision:`: zcode's
  # url and its `revision:` pin sit on different lines (opencode keeps both
  # on one). The single-line pattern silently missed zcode and sent it down the
  # bump-formula-pr path, which cannot rewrite a git pin at all.
  if [ -n "$FORMULA_PATH" ] \
    && docker exec "$CONTAINER" grep -qE 'url .*\.git' "$FORMULA_PATH" \
    && docker exec "$CONTAINER" grep -qE 'revision: "[0-9a-fA-F]{40}"' "$FORMULA_PATH"; then
    CURRENT_REV=$(docker exec "$CONTAINER" grep -oE 'revision: "[0-9a-fA-F]{40}"' "$FORMULA_PATH" | head -1 | cut -d'"' -f2)
    if [ -z "$CURRENT_REV" ]; then
      echo "::error::$FORMULA: git-revision formula but no revision pin found"
      echo "- ⚠️ $FORMULA: no revision pin found" >> "$GITHUB_STEP_SUMMARY"
      continue
    fi

    FORMULA_VERSION=$(docker exec "$CONTAINER" grep -oE '^  version "[^"]+"' "$FORMULA_PATH" | head -1 | cut -d'"' -f2 || true)
    if [ -z "$FORMULA_VERSION" ]; then
      FORMULA_VERSION=$(docker exec "$CONTAINER" grep -oE '^[[:space:]]+tag:[[:space:]]+"v?[^"]+"' "$FORMULA_PATH" | head -1 | sed -E 's/.*"v?([^"]+)"/\1/' || true)
    fi
    if [ -z "$FORMULA_VERSION" ]; then
      echo "::error::$FORMULA: git-revision formula but no version or tag found"
      echo "- ⚠️ $FORMULA: no version or tag found" >> "$GITHUB_STEP_SUMMARY"
      continue
    fi

    # Release-version scheme (opencode): resolve the git sha for LATEST.
    # These lookups run on the runner host (not the OHOS container).
    TARGET_SHA=""
    NEW_VERSION="$FORMULA_VERSION"
    EDIT_VERSION=false
    if [[ "$LATEST" =~ ^[0-9a-fA-F]{40}$ ]]; then
      if [ "$CURRENT_REV" = "$LATEST" ]; then
        echo "::notice::$FORMULA: already at HEAD $LATEST (livecheck reports it anyway — commit SHA sorts above the fixed version), skipping"
        echo "- ⏭️ $FORMULA: already at HEAD $LATEST" >> "$GITHUB_STEP_SUMMARY"
        continue
      fi
      TARGET_SHA="$LATEST"
    else
      if [ "$FORMULA_VERSION" = "$LATEST" ]; then
        echo "::notice::$FORMULA: already at $LATEST, skipping"
        echo "- ⏭️ $FORMULA: already at $LATEST" >> "$GITHUB_STEP_SUMMARY"
        continue
      fi
      # version→git mapping is formula-specific (repo, tag naming).
      # Which ref the release version maps to, and (when that ref can move) the
      # version file to re-check it against. opencode tags its releases
      # `v<version>`; zcode tags nothing — main carries the version in
      # package.json — so its pin is main's tip.
      GIT_REPO=""
      GIT_REF=""
      GIT_VERSION_FILE=""
      case "$FORMULA" in
        zcode|zcode-desktop)
          GIT_REPO="zai-org/ZCode"
          GIT_REF="refs/heads/main"
          GIT_VERSION_FILE="package.json"
          ;;
        *)
          echo "::error::$FORMULA: livecheck returned a non-sha version '$LATEST' but no version→git mapping is configured for it"
          echo "- ❌ $FORMULA: no version→git mapping" >> "$GITHUB_STEP_SUMMARY"
          continue
          ;;
      esac
      # `|| true` inside the $(): this script runs `bash -euo pipefail`, so an
      # unguarded `VAR=$(...)` whose command fails (network, HTTP error)
      # would kill the script AT THE ASSIGNMENT — silently, before the -z
      # checks below can route it to a per-formula ::error:: (observed
      # 2026-08-23 as a bare "exit code 1" with zero output).
      # Prefer the peeled `^{}` ref (annotated tags); lightweight tags and
      # branch refs have no peeled ref, so fall back to the plain ref.
      REF_REFS=$(git ls-remote "https://github.com/$GIT_REPO.git" \
        "$GIT_REF^{}" "$GIT_REF" 2>/dev/null || true)
      TARGET_SHA=$(awk '$2 ~ /\^\{\}$/ {print $1; exit}' <<< "$REF_REFS")
      if [ -z "$TARGET_SHA" ]; then
        TARGET_SHA=$(awk -v ref="$GIT_REF" '$2 == ref {print $1; exit}' <<< "$REF_REFS")
      fi
      if [ -z "$TARGET_SHA" ]; then
        echo "::error::$FORMULA: $GIT_REF not found in $GIT_REPO (livecheck scheme and upstream ref naming out of sync?)"
        echo "- ❌ $FORMULA: no $GIT_REF" >> "$GITHUB_STEP_SUMMARY"
        continue
      fi
      # A tag is fixed for a given release, but a branch ref keeps moving: main
      # can advance between livecheck reading package.json and the ls-remote
      # above, which would pin a commit whose package.json no longer matches the
      # version we are about to write into the formula. Re-read it at the
      # resolved commit and skip this run rather than ship the mismatch — the
      # next run sees the newer version and bumps to that.
      if [ -n "$GIT_VERSION_FILE" ]; then
        TIP_VERSION=$(curl -fsSL \
          "https://raw.githubusercontent.com/$GIT_REPO/$TARGET_SHA/$GIT_VERSION_FILE" 2>/dev/null \
          | jq -r '.version // empty' 2>/dev/null || true)
        if [ "$TIP_VERSION" != "$LATEST" ]; then
          echo "::warning::$FORMULA: $GIT_REF moved to ${TIP_VERSION:-unknown} (expected $LATEST); skipping this run"
          echo "- ⏭️ $FORMULA: $GIT_REF moved to ${TIP_VERSION:-unknown}, expected $LATEST" >> "$GITHUB_STEP_SUMMARY"
          continue
        fi
      fi
      NEW_VERSION="$LATEST"
      EDIT_VERSION=true
    fi

    if [ "$EDIT_VERSION" = true ]; then
      BRANCH="bump-${FORMULA}-${NEW_VERSION}"
      echo "release-version formula: version $FORMULA_VERSION -> $NEW_VERSION, pin $CURRENT_REV -> $TARGET_SHA (brew revision stanza dropped)"
      EDIT_AND_VERIFY="
        set -euo pipefail
        sed -i 's/revision: \"$CURRENT_REV\"/revision: \"$TARGET_SHA\"/' \"$FORMULA_PATH\"
        sed -i '/^[[:space:]]*tag:[[:space:]]*\"[^\"]*\",\\?[[:space:]]*$/d' \"$FORMULA_PATH\"
        if grep -qE '^  version \"' \"$FORMULA_PATH\"; then
          sed -i 's/^  version \"[^\"]*\"/  version \"$NEW_VERSION\"/' \"$FORMULA_PATH\"
        else
          sed -i '/revision: \"$TARGET_SHA\"/a\\  version \"$NEW_VERSION\"' \"$FORMULA_PATH\"
        fi
        sed -i '/^  revision [0-9][0-9]*$/d' \"$FORMULA_PATH\"
        grep -q 'revision: \"$TARGET_SHA\"' \"$FORMULA_PATH\"
        grep -q '^  version \"$NEW_VERSION\"' \"$FORMULA_PATH\"
        ! grep -qE '^[[:space:]]+tag:' \"$FORMULA_PATH\"
        ! grep -qE '^  revision [0-9]' \"$FORMULA_PATH\"
      "
    else
      # REV_N lives ONLY in the sha scheme: npm-scheme formulae have no
      # `revision N` stanza, and an unguarded no-match grep kills this script
      # at the assignment under `set -e + pipefail` (observed 2026-08-23:
      # bare exit 1, zero output, 0.6s after the candidate echo). The
      # trailing `|| true` tolerates both the no-match and docker hiccups;
      # REV_N=${REV_N:-0} only runs once the assignment itself can't throw.
      REV_N=$(docker exec "$CONTAINER" grep -oE '^  revision [0-9]+' "$FORMULA_PATH" \
        | grep -oE '[0-9]+' | head -1 || true)
      REV_N=${REV_N:-0}
      NEXT_REV_N=$((REV_N + 1))
      NEW_VERSION="${FORMULA_VERSION}_${NEXT_REV_N}"
      BRANCH="bump-${FORMULA}-${NEW_VERSION}"
      echo "git-revision formula: pin $CURRENT_REV -> $LATEST, brew revision $REV_N -> $NEXT_REV_N"
      EDIT_AND_VERIFY="
        set -euo pipefail
        sed -i 's/revision: \"$CURRENT_REV\"/revision: \"$TARGET_SHA\"/' \"$FORMULA_PATH\"
        sed -i 's/^  revision $REV_N\$/  revision $NEXT_REV_N/' \"$FORMULA_PATH\"
        grep -q 'revision: \"$TARGET_SHA\"' \"$FORMULA_PATH\"
        grep -q '^  revision $NEXT_REV_N' \"$FORMULA_PATH\"
      "
    fi

    if ! docker exec "$CONTAINER" bash -lc "$EDIT_AND_VERIFY"; then
      tap_git restore --source=HEAD --worktree -- "$FORMULA_PATH"
      echo "::error::$FORMULA: formula edit/verify failed"
      echo "- ❌ $FORMULA: formula edit failed" >> "$GITHUB_STEP_SUMMARY"
      continue
    fi

    if ! tap_git checkout -b "$BRANCH" || ! tap_git add "$FORMULA_PATH" || \
       ! tap_git commit -m "$FORMULA: update to $LATEST"; then
      echo "::error::$FORMULA: could not commit the candidate"
      tap_git restore --source=HEAD --staged --worktree -- "$FORMULA_PATH"
      continue
    fi
    publish_checked_branch || continue

    if [ "$EDIT_VERSION" = true ]; then
      PR_BODY="Automated version bump ($FORMULA $NEW_VERSION). Custom autobump path for git-revision formulae: livecheck's version is mapped to $GIT_REF and the git pin is the commit that resolves to. CI builds the new commit and publishes the bottle."
    else
      PR_BODY="Automated commit-pin bump ($FORMULA v2 branch HEAD). Custom autobump path for git-revision formulae (bun.rb pattern): bump-formula-pr rejects fixed-version bumps, so this updates the git revision pin and increments the brew revision. CI builds the new commit and publishes the bottle."
    fi

    PR_URL=$(gh pr create --repo social4hyq/homebrew-core \
      --head "$BRANCH" --base main \
      --title "$FORMULA $NEW_VERSION" \
      --body "$PR_BODY" \
      ) || { echo "::error::$FORMULA: gh pr create failed after a successful push"; echo "- ❌ $FORMULA $LATEST: push OK, gh pr create failed" >> "$GITHUB_STEP_SUMMARY"; continue; }

    PR_NUM="${PR_URL##*/}"
    gh pr edit "$PR_NUM" --repo social4hyq/homebrew-core --add-label bump-formula-pr
    close_superseded_prs "$FORMULA" "$PR_NUM"
    echo "- ✅ $FORMULA $LATEST: $PR_URL" >> "$GITHUB_STEP_SUMMARY"
    continue
  fi

  BRANCH="bump-${FORMULA}-${LATEST}"
  if ! tap_git checkout -b "$BRANCH" || \
     ! timeout 900 docker exec -e HOMEBREW_GITHUB_API_TOKEN="$GITHUB_TOKEN" "$CONTAINER" bash -lc \
       "$BREW_ENV brew bump-formula-pr --write-only --commit --no-audit --version=$LATEST $TAP/$FORMULA"; then
    echo "::warning::$FORMULA $LATEST: could not prepare the candidate"
    echo "- ⚠️ $FORMULA $LATEST: local bump failed; see job log" >> "$GITHUB_STEP_SUMMARY"
    # Brew can leave edited formulae or renamed aliases if it fails mid-bump.
    tap_git add -A
    tap_git restore --source=HEAD --staged --worktree -- .
    continue
  fi

  # brew test requires the VERSION_PINS files to carry the formula's version.
  if docker exec "$CONTAINER" grep -q 'VERSION_PINS = %w' "$FORMULA_PATH"; then
    if ! docker exec "$CONTAINER" bash -lc "
      set -euo pipefail
      cd \"$TAP_IN_CONTAINER\"
      git checkout -q \"$BRANCH\"
      python3 .github/scripts/sync-version-pin.py \"${FORMULA_PATH}\"
      git add -- \"${FORMULA_PATH}\" \"Resources/${FORMULA}\"
      git commit --amend --no-edit
    "; then
      echo "::error::$FORMULA: failed to synchronize the version pins"
      echo "- ❌ $FORMULA $LATEST: version pin sync failed" >> "$GITHUB_STEP_SUMMARY"
      tap_git restore --source=HEAD --staged --worktree -- .
      continue
    fi
  fi
  publish_checked_branch || continue

  PR_URL=$(gh pr create --repo social4hyq/homebrew-core \
    --head "$BRANCH" --base main \
    --title "$FORMULA $LATEST" \
    --body "Automated version bump via \`brew bump-formula-pr\`. Homebrew computed the new checksum. Patch preflight is advisory; pr-validate is the build gate.") \
    || { echo "::error::$FORMULA: gh pr create failed after a successful push"; echo "- ❌ $FORMULA $LATEST: push OK, gh pr create failed" >> "$GITHUB_STEP_SUMMARY"; continue; }

  PR_NUM="${PR_URL##*/}"
  gh pr edit "$PR_NUM" --repo social4hyq/homebrew-core --add-label bump-formula-pr
  close_superseded_prs "$FORMULA" "$PR_NUM"
  echo "- ✅ $FORMULA $LATEST: $PR_URL" >> "$GITHUB_STEP_SUMMARY"
done
