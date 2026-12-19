#!/bin/bash
# Bottle the built keg. UPLOAD=true resolves the next atomgit release tag
# (<formula>-v<ver>-rN); UPLOAD=false uses a throwaway CI tag and fake root-url.
# Writes tag=<TAG> to $GITHUB_OUTPUT; bottle + json land in bottle-out/.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

API=https://atomgit.com/api/v5/repos/social4hyq/homebrew-core
ATOMGIT_GIT_URL="https://atomgit.com/social4hyq/homebrew-core.git"

# Parse maximum integer rN suffix for `refs/tags/<base>-r<N>` from `git ls-remote` lines.
parse_max_release_revision() {
  local base="$1"
  local max
  max=$(sed -E 's/^.*\trefs\/tags\///; s/\^\{\}$//' \
    | { grep -E "^${base}-r[0-9]+$" || true; } \
    | sed "s/^${base}-r//" \
    | sort -n | tail -1)
  printf '%s\n' "${max:-0}"
}

# Resolve max existing <base>-rN via single `git ls-remote` query instead of
# paginating all 2,000+ AtomGit releases over HTTP (avoiding concurrent 429/502s).
resolve_max_release_revision() {
  local base="$1"
  local attempt tags_out
  for attempt in 1 2 3; do
    if tags_out=$(git ls-remote --tags "$ATOMGIT_GIT_URL" "refs/tags/${base}-r*" 2>/dev/null); then
      parse_max_release_revision "$base" <<< "$tags_out"
      return 0
    fi
    [ "$attempt" = 3 ] && return 1
    echo "::warning::git ls-remote tags for ${base}-r* attempt $attempt failed, retrying in 5s" >&2
    sleep 5
  done
  return 1
}

ag_tag_status() {
  local tag="$1"
  curl -sS -m 30 --retry 3 --retry-delay 5 --retry-connrefused --retry-all-errors \
    -o /dev/null -w "%{http_code}" \
    -H "Authorization: Bearer $ATOMGIT_TOKEN" \
    "$API/releases/tags/$tag"
}

main() {
  VER=$(cbrew "info --json=v2 $TAP/$FORMULA" | jq -r '.formulae[0].versions.stable')
  BASE="${FORMULA}-v${VER}"

  if [ "$UPLOAD" = "true" ]; then
    MAX=$(resolve_max_release_revision "$BASE") || {
      echo "::error::failed to query existing tags for ${BASE}-r* on AtomGit"
      exit 1
    }
    TAG="${BASE}-r$(( MAX + 1 ))"
    # The computed tag must not exist; reuse would overwrite published bottles
    HTTP_CODE=$(ag_tag_status "$TAG") || HTTP_CODE="000"
    case "$HTTP_CODE" in
      200)
        echo "::error::tag $TAG already exists, refusing to reuse (protects published bottles)"
        exit 1
        ;;
      404) ;;
      *)
        echo "::error::AtomGit tag check for $TAG returned unexpected HTTP $HTTP_CODE"
        exit 1
        ;;
    esac
    ROOT="https://atomgit.com/social4hyq/homebrew-core/releases/download/$TAG"
  else
    TAG="${BASE}-ci${RUN_NUMBER}"
    ROOT="https://github.com/social4hyq/homebrew-core/releases/download/$TAG"
    # PR 0b private CI: when PRIVATE_ROOT_URL is set (and only on the upload=false
    # branch), point the bottle JSON's root_url at private storage. The public
    # upload=true path above is untouched. Refuse a public atomgit host here too.
    if [ -n "${PRIVATE_ROOT_URL:-}" ]; then
      case "$PRIVATE_ROOT_URL" in
        *atomgit.com*) echo "::error::PRIVATE_ROOT_URL must not point at the public atomgit host"; exit 1 ;;
      esac
      ROOT="$PRIVATE_ROOT_URL"
    fi
  fi

  echo "tag=$TAG" >> "$GITHUB_OUTPUT"
  echo "== version=$VER tag=$TAG =="

  # --skip-relocation: OHOS disables placeholder rewriting in both directions (bottle
  # packing and pour), so brew's relocatability probe only ever downgrades formulae to an
  # absolute-path cellar — never anything better. Matches upstream harmonybrew/core, whose
  # 4700+ formulae are uniformly :any_skip_relocation.
  docker exec -w /root "$CONTAINER" bash -lc \
    "$BREW_ENV brew bottle --skip-relocation --json --root-url $ROOT $TAP/$FORMULA"
  mkdir -p bottle-out
  # `brew bottle` inserts a rebuild number segment (e.g. codex-0.144.5.arm64_
  # ohos.bottle.2.tar.gz) whenever the keg's content-hash differs from what
  # the formula's already-committed bottle block records for the same
  # version — a plain *.bottle.tar.gz glob misses that "*.N." variant
  # entirely (confirmed 2026-07-20, codex's first automated rebuild).
  cexec "mv /root/*.bottle*.tar.gz /root/*.bottle*.json '$TAP_IN_CONTAINER/bottle-out/'"
  ls -la bottle-out/
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
