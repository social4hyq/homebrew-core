#!/bin/bash
# Upload the bottle to the atomgit release $TAG, merge the bottle block back
# into the formula, and push to $PUSH_REF (default main; a PR's own head
# branch when called from pr-validate.yml — see bottle-build.yml).
source "$(dirname "$0")/lib.sh"
source "$(dirname "$0")/atomgit-upload.sh"

: "${PUSH_REF:=main}"
: "${REASON:=}"

BOTTLE=$(ls bottle-out/*.tar.gz | head -1)
FILENAME=$(basename "$BOTTLE")

# 1. get-or-create release (atomgit returns no release id; keyed by tag)
# TODO(M3): a flaky GET falls through to POST and hits a confusing 409
# target_commitish is always "main", never $PUSH_REF: atomgit only mirrors
# GitHub main (sync-to-atomgit.yml), so a PR branch that hasn't merged yet
# doesn't exist as a ref on atomgit at all — pointing target_commitish at it
# 400s with "<branch> is not exist" (confirmed 2026-07-20). The release/tag
# only hosts the uploaded bottle asset (addressed by root_url); it doesn't
# need to correspond to a real commit on atomgit's side.
BODY="$TAG bottle (CI run $RUN_NUMBER)"
[ -n "$REASON" ] && BODY="$BODY — $REASON"
if ! ag "$API/releases/tags/$TAG" >/dev/null; then
  # AtomGit has returned HTTP 400 together with a fully created release object
  # for new bottle tags. Do not fail on the HTTP status here: parse the body
  # and accept only the response that actually names the requested tag. Any
  # other body or transport error aborts.
  CREATE_RESP=$(curl -q -sS -m 30 --retry 3 --retry-delay 5 --retry-connrefused \
    -H "Authorization: Bearer $ATOMGIT_TOKEN" -X POST -H "Content-Type: application/json" \
    -d "$(jq -n --arg tag "$TAG" --arg name "Harmonybrew bottle" --arg body "$BODY" \
          '{tag_name: $tag, name: $name, target_commitish: "main", body: $body}')" \
    "$API/releases") || exit $?
  if [ "$(printf '%s' "$CREATE_RESP" | jq -r '.tag_name // empty')" != "$TAG" ]; then
    printf '%s\n' "$CREATE_RESP" >&2
    echo "::error::AtomGit did not create release $TAG" >&2
    exit 1
  fi
fi

# 2. tune TCP for the trans-Pacific OBS upload. CUBIC's loss-based window
#    never fills this long-fat path — obs-upload-tune (run 29714217969,
#    2026-07-20) caught a slow window and measured 45.85 KB/s on unmodified
#    CUBIC vs 4577 KB/s with BBR + fq pacing + larger send/receive buffers +
#    a bumped initial congestion window (~100x). Best-effort: a runner
#    without CAP_NET_ADMIN just keeps CUBIC and the PUT below still runs,
#    only slower. Deliberately does NOT touch the live interface's qdisc
#    (tc qdisc replace broke DNS resolution outright on 3 of 4 probe runs —
#    see obs-upload-tune history) — BBR's in-kernel pacing fallback works
#    without it.
sudo modprobe tcp_bbr 2>/dev/null || true
sudo sysctl -q -w net.core.default_qdisc=fq net.ipv4.tcp_congestion_control=bbr \
  net.core.wmem_max=134217728 net.core.rmem_max=134217728 \
  net.ipv4.tcp_wmem='4096 262144 134217728' net.ipv4.tcp_rmem='4096 262144 134217728' 2>/dev/null || true
DEFROUTE=$(ip route show default 2>/dev/null)
[ -n "$DEFROUTE" ] && { sudo ip route change $DEFROUTE initcwnd 64 initrwnd 64 2>/dev/null || true; }

if ! atomgit_upload_asset "$TAG" "$BOTTLE" "$FILENAME"; then
  echo "::error::could not upload $FILENAME to AtomGit release $TAG"
  exit 1
fi

# 4. merge bottle block back (--merge takes the json file, not the formula name)
docker exec -w "$TAP_IN_CONTAINER/bottle-out" "$CONTAINER" bash -lc \
  "$BREW_ENV brew bottle --merge --write ./*.bottle.json"
# brew committed as root in-container; restore ownership before git push
sudo chown -R "$(id -u):$(id -g)" "$GITHUB_WORKSPACE"

# 5. Land the bottle commit. Two paths share one push helper:
#    - $PUSH_REF is a PR branch (pr-validate.yml workflow_call): push directly
#      to that branch; the PR's own merge carries it into main.
#    - $PUSH_REF is main (manual bottle-build.yml dispatch): the protect-main
#      ruleset requires the `label` status check, which only a PR merge can
#      satisfy — no token bypasses required-status-checks for a direct push
#      (verified 2026-08-13: 5 manual dispatches all built+uploaded fine but
#      were rejected at push with "Required status check 'label' is expected").
#      So push to a bot branch and open + merge a PR. HEAD is a bottle
#      write-back commit ("<formula>: update ... bottle." from `brew bottle
#      --merge --write`), and detect-changes.sh skips the rebuild for exactly
#      that commit shape — verified 2026-08-13: such a PR reaches ci-passed in
#      ~10s with build/light-check/upstream-diff all skipped, no redundant CI.
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add Formula/
# `brew bottle --merge --write` above already committed with the standard
# "<formula>: update <ver> bottle." message; this fallback only fires if it
# didn't, and is kept BOTTLE_COMMIT_RE-shaped so a resulting bot PR is still
# treated as a write-back (detect skips the rebuild).
COMMIT_MSG="${FORMULA}: update ${TAG} bottle."
git diff --cached --quiet || git commit -m "$COMMIT_MSG"

git config --unset-all http.https://github.com/.extraheader || true
GH_PUSH_URL="https://social4hyq:${BOT_PUSH_TOKEN}@github.com/social4hyq/homebrew-core.git"

# Push HEAD to $1, fetch+rebase retrying on non-fast-forward (concurrent
# per-formula publishes can race). The retry is strict by design:
#   - never carry a half-done rebase into the next attempt (rebase --abort);
#   - never merge in a remote tip that does not descend from our checkout
#     base (a force-pushed / polluted branch would otherwise get replayed
#     onto the PR — 2026-08-15: a stale-branch build matrix pushed foreign
#     deepseek-harness commits onto rebump-opencode2 this way);
#   - a content conflict (two jobs editing the same file) is a human problem:
#     abort loudly instead of pushing a conflicted state;
#   - after a clean rebase, HEAD must be exactly FETCH_HEAD + our own single
#     bottle commit — anything else means foreign commits were replayed.
# A real failure leaves the atomgit release uploaded but the branch untouched,
# with an actionable error instead of a corrupted PR branch.
push_bottle_commit() {  # $1 = destination ref (HEAD:$1)
  # The bottle write-back is a single commit on the checkout base
  # (pull_request.head.sha for PR runs; the pre-push HEAD for manual
  # dispatches). Remember both before any retry mutates local state.
  base_sha=$(git rev-parse "HEAD^" 2>/dev/null || git rev-parse HEAD)
  for i in 1 2 3; do
    if git push "$GH_PUSH_URL" "HEAD:$1" 2>/dev/null; then return 0; fi
    [ "$i" = 3 ] && { echo "::error::push to $1 failed 3 times; atomgit release $TAG already uploaded, verify the bottle merge manually"; exit 1; }
    echo "::warning::push to $1 rejected (concurrent update?), fetch+rebase retry ($i/3)"
    # Clear any leftover rebase state from a previous failed attempt.
    git rebase --abort 2>/dev/null || true
    git fetch origin "$1" 2>/dev/null || {
      echo "::error::fetch of origin/$1 failed; release $TAG already uploaded, verify the bottle merge manually"; exit 1; }
    # The remote tip must descend from OUR base; otherwise the branch was
    # rewritten under us (force-push/pollution) and rebasing would replay
    # foreign commits onto it.
    if ! git merge-base --is-ancestor "$base_sha" "FETCH_HEAD"; then
      echo "::error::remote $1 does not descend from $(git rev-parse --short "$base_sha") (force-pushed or polluted?); release $TAG already uploaded, merge manually"
      exit 1
    fi
    if ! git rebase "FETCH_HEAD"; then
      git rebase --abort
      echo "::error::rebase onto $1 conflicted (concurrent edit of the same file?); release $TAG already uploaded, merge manually"
      exit 1
    fi
    # Sanity: only our own bottle commit may sit on top of the remote tip.
    if [ "$(git rev-list --count "FETCH_HEAD..HEAD")" != "1" ]; then
      echo "::error::rebase produced $(git rev-list --count "FETCH_HEAD..HEAD") commits on top of origin/$1 (expected 1); release $TAG already uploaded, merge manually"
      exit 1
    fi
    sleep 5
  done
}

if [ "$PUSH_REF" = "main" ]; then
  BOT_BRANCH="bot/bottle/${FORMULA}/run-${RUN_NUMBER}"
  push_bottle_commit "$BOT_BRANCH"
  # Use BOT_PUSH_TOKEN (admin PAT) — not GITHUB_TOKEN — for pr create/view/merge:
  # the workflow GITHUB_TOKEN lacks pull-requests:write AND its events don't
  # trigger downstream workflows (GitHub anti-recursion), so pr-validate would
  # never run and ci-passed would never land. A PAT both has the scope and its
  # events trigger pr-validate on the bot PR.
  if ! PR_URL="$(GH_TOKEN="$BOT_PUSH_TOKEN" gh pr create --base main --head "$BOT_BRANCH" --repo social4hyq/homebrew-core \
        --title "${FORMULA}: rebuild bottle ${TAG}" \
        --body "Auto-generated by bottle-build.yml manual dispatch (run ${RUN_NUMBER}). HEAD is a bottle write-back commit, so pr-validate skips the rebuild and runs only lint-commits + label. Auto-merges once ci-passed.")"; then
    echo "::error::gh pr create for $BOT_BRANCH failed; atomgit release $TAG uploaded, open the PR manually"
    exit 1
  fi
  PR_NUM="$(basename "$PR_URL")"
  echo "::notice::opened bottle PR #$PR_NUM ($PR_URL); waiting for ci-passed"
  # A bottle-writeback PR reaches ci-passed in ~10-60s; poll up to ~5min.
  for i in $(seq 1 30); do
    if GH_TOKEN="$BOT_PUSH_TOKEN" gh pr view "$PR_NUM" --repo social4hyq/homebrew-core --json labels -q '[.labels[].name]' 2>/dev/null | grep -q '"ci-passed"'; then
      break
    fi
    sleep 10
  done
  if ! GH_TOKEN="$BOT_PUSH_TOKEN" gh pr merge "$PR_NUM" --merge --admin --delete-branch --repo social4hyq/homebrew-core; then
    echo "::error::bottle PR #$PR_NUM did not reach ci-passed/merge within ~5min; atomgit release $TAG uploaded, merge manually: $PR_URL"
    exit 1
  fi
  echo "::notice::bottle PR #$PR_NUM merged to main"
else
  # PR-branch path (pr-validate workflow_call) — direct push, unchanged.
  push_bottle_commit "$PUSH_REF"
fi
# atomgit main is kept in sync by sync-to-atomgit.yml on push to GitHub main.
# Neither a PR-branch push nor the bot-branch push above is main, so neither
# triggers that sync directly; atomgit picks the bottle up once the PR merges.

# 6. Reuse one GitHub mirror release per formula version. Bottle filenames
# retain their revision and rebuild suffixes. AtomGit hosts the primary URL.
MIRROR_REPO=social4hyq/homebrew-core
MIRROR_TAG=$(bottle_mirror_tag "$TAG") || {
  echo "::warning::could not derive the formula-version mirror tag from $TAG"
  exit 0
}
update_desktop_release_notes() { # $1 = GitHub mirror tag, $2 = metadata JSON path
  local mirror_tag=$1 metadata=$2 current notes
  current=$(gh release view "$mirror_tag" -R "$MIRROR_REPO" --json body -q .body 2>/dev/null || true)
  if ! notes=$(python3 -I - "$current" "$metadata" <<'PYEOF'
import json
import sys

body, metadata_path = sys.argv[1], sys.argv[2]
meta = json.load(open(metadata_path, encoding="utf-8"))
start = "<!-- harmonybrew-desktop-app:start -->"
end = "<!-- harmonybrew-desktop-app:end -->"
if start in body and end in body:
    pre = body.split(start, 1)[0].rstrip()
    post = body.split(end, 1)[1].lstrip("\n")
    rest = "\n\n".join(part for part in (pre, post) if part)
else:
    rest = body.strip()
block = "\n".join([
    start,
    "## 桌面应用安装包",
    "",
    f"- 应用：{meta.get('name') or meta.get('formula')}",
    f"- 文件：`{meta.get('file')}`（{meta.get('size')} 字节）",
    f"- SHA-256：`{meta.get('sha256')}`",
    f"- 安装：AtomGit 提供可直接双击的 `.app`；GitHub 镜像为压缩包，解压后双击 `.app`。",
    f"- AtomGit 下载：{meta.get('atomgit_url') or '（未上传）'}",
    f"- GitHub 镜像：{meta.get('github_url') or '（未上传）'}",
    end,
])
print((rest + "\n\n" if rest else "") + block)
PYEOF
); then
    echo "::warning::could not render GitHub mirror release notes for $mirror_tag"
    return 0
  fi
  gh release edit "$mirror_tag" -R "$MIRROR_REPO" --notes "$notes" >/dev/null || \
    echo "::warning::could not update GitHub mirror release notes for $mirror_tag"
}

publish_desktop_app() { # $1 = GitHub mirror tag
  local mirror_tag=$1 report=app-out/report.json spec="Resources/$FORMULA/app-package.json"
  local -a app_files=()
  shopt -s nullglob
  app_files=(app-out/*.app)
  shopt -u nullglob
  [ "${#app_files[@]}" -gt 0 ] || return 0
  if [ ! -f "$report" ]; then
    echo "::warning::$FORMULA produced an .app without app-out/report.json; skipping release upload"
    return 0
  fi
  local out_dir version archive metadata before after
  out_dir=$(mktemp -d)
  version=$(jq -r '.version_name // empty' "$report")
  if [ -z "$version" ]; then
    echo "::warning::$FORMULA app-out/report.json has no version_name; skipping release upload"
    rm -rf "$out_dir"
    return 0
  fi
  local github_archive_name="$FORMULA-$version-app.tar.xz"
  if ! python3 -I .github/scripts/desktop_apps.py bundle \
      --formula "$FORMULA" --app "${app_files[0]}" --report "$report" --spec "$spec" \
      --out-dir "$out_dir" --atomgit-tag "$TAG" --github-tag "$mirror_tag" \
      --github-file "$github_archive_name"; then
    echo "::warning::could not stage desktop app bundle for $FORMULA"
    rm -rf "$out_dir"
    return 0
  fi
  archive="$out_dir/$FORMULA-$version.app"
  github_archive="$out_dir/$github_archive_name"
  metadata="$out_dir/$FORMULA-$version.app.json"
  XZ_OPT="-9e -T0" tar -cJf "$github_archive" -C "$out_dir" "$(basename "$archive")"
  before=$(sha256sum "$archive" | cut -d ' ' -f 1)

  # The GitHub version-scoped release normally exists from the bottle mirror;
  # make sure it is present even when github_bottle_mirror failed earlier.
  if ! gh release view "$mirror_tag" -R "$MIRROR_REPO" >/dev/null 2>&1; then
    gh release create "$mirror_tag" -R "$MIRROR_REPO" \
      --title "$mirror_tag" \
      --notes "Desktop app package for $mirror_tag (AtomGit release: $TAG)." || true
  fi
  if gh release upload "$mirror_tag" "$github_archive" "$metadata" --clobber -R "$MIRROR_REPO"; then
    echo "uploaded desktop app archive to GitHub release $mirror_tag: $(basename "$github_archive")"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
      echo "desktop_app_published=true" >> "$GITHUB_OUTPUT"
    fi
  else
    echo "::warning::could not upload $(basename "$github_archive") to GitHub release $mirror_tag"
  fi

  if atomgit_upload_asset "$TAG" "$archive" "$(basename "$archive")"; then
    echo "uploaded desktop app to AtomGit release $TAG: $(basename "$archive")"
  else
    echo "::warning::could not upload $(basename "$archive") to AtomGit release $TAG (GitHub mirror retains it)"
  fi

  update_desktop_release_notes "$mirror_tag" "$metadata"
  after=$(sha256sum "$archive" | cut -d ' ' -f 1)
  [ "$before" = "$after" ] || echo "::error::desktop app archive changed while publishing $FORMULA"
  echo "::notice::desktop download ready for $FORMULA $version: $(basename "$archive")"
  rm -rf "$out_dir"
  return 0
}

if github_bottle_mirror "$MIRROR_REPO" "$MIRROR_TAG" "$BOTTLE" "$FILENAME" "$TAG" "$RUN_NUMBER"; then
  echo "github mirror release $MIRROR_TAG done"
else
  echo "::warning::GitHub mirror $MIRROR_TAG could not publish or verify $FILENAME; AtomGit publish is complete"
  echo "- GitHub mirror $MIRROR_TAG could not publish or verify $FILENAME (AtomGit publish OK)" >> "$GITHUB_STEP_SUMMARY"
fi

# 7. Publish the signed desktop .app (when this formula has an app-package
# spec and signing succeeded) to both release hosts and write its metadata
# sidecar for the automatically generated download page. Failures here must
# not undo a successful bottle publish.
if [ "${DESKTOP_CANDIDATE:-false}" != true ] && ! publish_desktop_app "$MIRROR_TAG"; then
  echo "::warning::desktop app publishing failed for $FORMULA (bottle publish already completed)"
fi
