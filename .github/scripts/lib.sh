# Shared helpers for CI scripts (sourced, not executed)
set -euo pipefail

: "${CONTAINER:=ohos}"
: "${BREW_ENV:=HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1}"

TAP=social4hyq/core

# Map an AtomGit bottle tag (<formula>-v<version>-rN) to its GitHub mirror
# release tag (<formula>-v<version>).
bottle_mirror_tag() {
  local tag=$1
  [[ "$tag" =~ ^(.+-v.+)-r[0-9]+$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# Publish an immutable bottle asset into the version-scoped GitHub mirror.
# A repeat with the same filename succeeds only when the bytes match; an
# asset-name collision with different bytes is reported and left untouched.
github_bottle_mirror() {
  local repo=$1 tag=$2 bottle=$3 filename=$4 source_tag=$5 run_number=$6
  local endpoint notes release digest expected size actual_size
  endpoint="repos/$repo/releases/tags/$tag"
  notes="Bottle mirror for $tag; primary AtomGit bottle: $source_tag (CI run $run_number)."

  if ! release=$(gh api "$endpoint" 2>/dev/null); then
    if gh release create "$tag" "$bottle" -R "$repo" --title "$tag" --notes "$notes"; then
      release=$(gh api "$endpoint") || return 1
    else
      # A concurrent publish may have created the version release.
      release=$(gh api "$endpoint") || return 1
    fi
  fi

  if ! jq -e --arg name "$filename" 'any(.assets[]; .name == $name)' <<< "$release" >/dev/null; then
    gh release upload "$tag" -R "$repo" "$bottle" || true
    release=$(gh api "$endpoint") || return 1
  fi

  digest=$(jq -r --arg name "$filename" '.assets[] | select(.name == $name) | .digest // empty' <<< "$release") || return 1
  size=$(stat -c%s "$bottle") || return 1
  expected="sha256:$(sha256sum "$bottle" | cut -d ' ' -f 1)"
  actual_size=$(jq -r --arg name "$filename" '.assets[] | select(.name == $name) | .size' <<< "$release") || return 1
  if [ -n "$digest" ]; then
    [ "$digest" = "$expected" ] || {
      echo "::warning::GitHub mirror asset $tag/$filename has a different SHA-256; leaving it unchanged"
      return 1
    }
  elif [ "$actual_size" != "$size" ]; then
    echo "::warning::GitHub mirror asset $tag/$filename has a different size; leaving it unchanged"
    return 1
  fi

  gh release edit "$tag" -R "$repo" --title "$tag" --notes "$notes" || \
    echo "::warning::could not update notes for GitHub mirror $tag"
}

# Run a shell command inside the OHOS container
cexec() { docker exec "$CONTAINER" bash -lc "$*"; }

# Run brew inside the container with the standard env
cbrew() { cexec "$BREW_ENV brew $*"; }
