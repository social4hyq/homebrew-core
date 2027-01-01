#!/bin/bash
# Find files under Patches/ that no Formula/**/*.rb references (and orphaned
# Resources/ directories, see below) and open a PR removing them. Most formulae name each patch literally, but a formula may
# apply a generated list through a dynamic path such as
# `file "Patches/bun-legacy/#{p}.patch"`, or glob a directory at load time
# such as `Dir[patch_root/"Patches/bun/*.patch"].each { patch { file
# Pathname(path)... } }` — either a single-level glob (bun.rb) or a
# recursive one, `Patches/x/**/*.patch` (bun-legacy.rb, whose patches keep
# their original nested directory layout). Either way the per-file path
# passed to `file` is computed, not a literal, so only the glob's own
# directory fragment is visible to a static grep; every file beneath the
# resulting static prefix is intentionally retained. Never deletes directly
# on main —
# same "bot pushes a branch, gh pr create" shape as autobump.sh,
# including using GITHUB_TOKEN (github-actions[bot]) rather than a personal
# PAT — this only pushes a fresh non-main branch and opens/labels a PR
# against it, neither of which needs the ruleset-bypass admin PAT that
# pushing bottle commits directly to main requires.
set -euo pipefail

UNUSED=()
# A dynamic formula patch path cannot be matched against an individual patch
# filename literally. Record its static directory prefix first. This is
# deliberately conservative: if formula logic constructs a patch path, do not
# propose deletion for files that could be selected by that logic.
DYNAMIC_PREFIXES=()
while IFS= read -r -d '' formula; do
  while IFS= read -r line; do
    if [[ "$line" =~ file[[:space:]]+\"(Patches/[^\"#]*)\#\{[^}]+\} ]]; then
      DYNAMIC_PREFIXES+=("${BASH_REMATCH[1]}")
    fi
    if [[ "$line" =~ (Patches/[^\"\'*]*/)(\*\*/)?\*\.patch ]]; then
      DYNAMIC_PREFIXES+=("${BASH_REMATCH[1]}")
    fi
    # A formula may build a path object pointing at a patch directory and then
    # join file names onto it (for example patch_dir/"0001.patch"). Retain that
    # directory conservatively instead of treating every file below it as unused.
    if [[ "$line" =~ Patches/[A-Za-z0-9@+._/-]+ ]]; then
      prefix="${BASH_REMATCH[0]}"
      if [[ -d "$prefix" ]]; then
        DYNAMIC_PREFIXES+=("${prefix%/}/")
      fi
    fi
  done < "$formula"
done < <(find Formula -type f -name '*.rb' -print0)

while IFS= read -r -d '' patch; do
  rel="${patch#./}"
  referenced=false
  if grep -rqF "$rel" Formula/ 2>/dev/null; then
    referenced=true
  else
    for prefix in "${DYNAMIC_PREFIXES[@]}"; do
      if [[ "$rel" == "$prefix"* ]]; then
        referenced=true
        break
      fi
    done
  fi
  if ! "$referenced"; then
    UNUSED+=("$rel")
  fi
done < <(find Patches -type f \( -name '*.patch' -o -name '*.diff' \) -print0 | sort -z)

# Resources/ holds tap-authored non-patch files (shell sources, icons, scripts,
# HAP templates). They are copied by directory or by computed name, so they are
# kept per directory, not per file: Resources/<formula>/ stays while
# Formula/*/<formula>.rb exists and mentions "Resources/<formula>";
# Resources/_shared/<name>/ stays while any formula mentions
# "Resources/_shared/<name>". The reference may be a quoted string or a `%w`
# literal, so match the path without requiring a leading quote. Anything else
# is an orphan.
if [ -d Resources ]; then
  while IFS= read -r -d '' dir; do
    name="${dir#Resources/}"
    if [ "$name" = "_shared" ]; then
      while IFS= read -r -d '' file; do
        if ! grep -rqF "$file" Formula/ 2>/dev/null; then
          UNUSED+=("$file")
        fi
      done < <(find "$dir" -mindepth 1 -maxdepth 1 -type f -print0 | sort -z)
      while IFS= read -r -d '' sub; do
        if ! grep -rqF "$sub" Formula/ 2>/dev/null; then
          while IFS= read -r -d '' f; do UNUSED+=("$f"); done < <(find "$sub" -type f -print0 | sort -z)
        fi
      done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d -print0 | sort -z)
      continue
    fi
    if ! grep -qF "$dir" Formula/*/"$name".rb 2>/dev/null; then
      while IFS= read -r -d '' f; do UNUSED+=("$f"); done < <(find "$dir" -type f -print0 | sort -z)
    fi
  done < <(find Resources -mindepth 1 -maxdepth 1 -type d -print0 | sort -z)
fi

echo "### remove-unused-patches" >> "$GITHUB_STEP_SUMMARY"

if [ "${#UNUSED[@]}" -eq 0 ]; then
  echo "no unused patches found" >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

echo "unused patch(es): ${#UNUSED[@]}" >> "$GITHUB_STEP_SUMMARY"
for f in "${UNUSED[@]}"; do
  echo "- \`$f\`" >> "$GITHUB_STEP_SUMMARY"
done

# Allows validation of the classifier without deleting files, creating a
# commit, or contacting GitHub.
if [ "${DRY_RUN:-0}" = 1 ]; then
  exit 0
fi

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

# Stable branch name (not per-run, unlike RUN_ID) so a later run with the
# same or a shrunk/grown finding set updates the existing PR instead of
# piling up a new one every week — mirrors autobump.sh's deterministic
# branch-name-as-dedup-key approach, but force-pushed since the content
# (not just "does a branch exist") can legitimately change run to run.
BRANCH="remove-unused-patches"
git checkout -B "$BRANCH"
git rm -q "${UNUSED[@]}"

# Clean up any patch directory left empty by the removal above
for f in "${UNUSED[@]}"; do
  dir=$(dirname "$f")
  [ -d "$dir" ] && [ -z "$(ls -A "$dir")" ] && git rm -rq --ignore-unmatch "$dir" 2>/dev/null || true
done

git commit -q -m "chore: remove unused patch(es)

$(printf '%s\n' "${UNUSED[@]}" | sed 's/^/- /')"

git push -qf "https://x-access-token:${GITHUB_TOKEN}@github.com/social4hyq/homebrew-core.git" "$BRANCH" \
  || { echo "::error::failed to push $BRANCH"; exit 1; }

EXISTING=$(gh pr list --repo social4hyq/homebrew-core --head "$BRANCH" --state open --json url --jq '.[0].url // empty')
if [ -n "$EXISTING" ]; then
  echo "PR already open: $EXISTING" >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

PR_URL=$(gh pr create --repo social4hyq/homebrew-core \
  --head "$BRANCH" --base main \
  --title "chore: remove unused patch(es)" \
  --body "Automated by \`remove-unused-patches.yml\`. Found ${#UNUSED[@]} file(s) under \`Patches/\` that no formula in \`Formula/\` references by path:

$(printf '%s\n' "${UNUSED[@]}" | sed 's/^/- `/;s/$/`/')

Review before merging — a patch can be legitimately unreferenced for a moment mid-migration. Dynamic formula patch paths are treated conservatively as references to their static directory prefix.") \
  || { echo "::error::gh pr create failed after a successful push"; exit 1; }

echo "opened $PR_URL" >> "$GITHUB_STEP_SUMMARY"
