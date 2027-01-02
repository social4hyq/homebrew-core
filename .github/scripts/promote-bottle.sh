#!/bin/bash
# Promote a formula's staged bottle (and optional embedded app) artifacts from
# a passing pr-validate run on the merged PR's head SHA.
#
# Modes:
#   rewrite-root-url <bottle-json> <new-root-url>
#     Rewrite .*.bottle.root_url in place and verify the bottle tarball exists
#     with a matching sha256.
#
#   stage
#     Env: FORMULA, PROMOTE_FROM_SHA, GITHUB_REPOSITORY, GH_TOKEN, ATOMGIT_TOKEN,
#          GITHUB_OUTPUT, TAP, CONTAINER, BREW_ENV
#     Outputs:
#       promoted=true|false
#       tag=<formula>-v<ver>-rN   (when promoted=true)
#       source_run_id=<run_id>    (when promoted=true)
#     If no matching valid artifact is found for the merged PR head SHA, emits
#     promoted=false so the caller falls back to a full source build.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

bottle_version() {
  local json_path="$1"
  jq -r '.[] | .formula // empty | if ((.versions.stable // "") != "") then .versions.stable else ((.pkg_version // "") | sub("_[0-9]+$"; "")) end' "$json_path" | head -n 1
}

rewrite_root_url() {
  local json_path="$1" new_root="$2"
  local tmp_json dir count
  [ -f "$json_path" ] || { echo "::error::bottle json not found: $json_path" >&2; return 1; }
  [ -n "$new_root" ] || { echo "::error::new root_url is empty" >&2; return 1; }
  case "$new_root" in
    https://*) ;;
    *) echo "::error::invalid root_url (must be https://): $new_root" >&2; return 1 ;;
  esac

  dir="$(dirname "$json_path")"
  tmp_json="$(mktemp "${json_path}.XXXXXX")"
  if ! jq --arg root "$new_root" '
      if type != "object" or length == 0 then error("expected non-empty bottle json object")
      else with_entries(.value.bottle.root_url = $root)
      end
    ' "$json_path" > "$tmp_json"; then
    rm -f "$tmp_json"
    return 1
  fi

  count="$(jq --arg root "$new_root" '[.[] | select(.bottle.root_url == $root)] | length' "$tmp_json")"
  if [ "${count:-0}" -lt 1 ]; then
    rm -f "$tmp_json"
    echo "::error::no bottle entries updated in $json_path" >&2
    return 1
  fi

  # Verify every referenced tarball exists alongside the JSON and matches sha256.
  local row local_name expected_sha actual_sha tarball
  while IFS=$'\t' read -r local_name expected_sha; do
    [ -n "$local_name" ] || continue
    tarball="$dir/$local_name"
    if [ ! -f "$tarball" ]; then
      rm -f "$tmp_json"
      echo "::error::staged bottle tarball missing: $tarball" >&2
      return 1
    fi
    actual_sha="$(sha256sum "$tarball" | cut -d ' ' -f 1)"
    if [ "$actual_sha" != "$expected_sha" ]; then
      rm -f "$tmp_json"
      echo "::error::sha256 mismatch for $tarball (expected $expected_sha, got $actual_sha)" >&2
      return 1
    fi
  done < <(jq -r '.[].bottle.tags[] | [(.local_filename // .filename), .sha256] | @tsv' "$tmp_json")

  mv "$tmp_json" "$json_path"
}

resolve_candidate_shas() {
  local sha="$1" repo="$2"
  local -a shas=()
  # For merge commits, second parent is the exact PR head SHA.
  local p2
  if p2="$(git rev-parse --verify "${sha}^2" 2>/dev/null)"; then
    shas+=("$p2")
  fi
  # Also query GitHub API (handles rebase-merge commits where HEAD has 1 parent).
  if [ -n "${GH_TOKEN:-}" ] && [ -n "$repo" ]; then
    local api_shas
    if api_shas="$(gh api "repos/${repo}/commits/${sha}/pulls" --jq '.[].head.sha' 2>/dev/null)"; then
      while IFS= read -r s; do
        [ -n "$s" ] || continue
        local seen=0 existing
        for existing in "${shas[@]:-}"; do
          [ "$existing" = "$s" ] && seen=1 && break
        done
        [ "$seen" -eq 0 ] && shas+=("$s")
      done <<< "$api_shas"
    fi
  fi
  printf '%s\n' "${shas[@]:-}"
}

emit_not_promoted() {
  local reason="$1"
  echo "::notice::promote skipped ($reason); falling back to full source build"
  [ -n "${GITHUB_OUTPUT:-}" ] && echo "promoted=false" >> "$GITHUB_OUTPUT"
  return 0
}

find_matching_artifact_run() {
  local repo="$1" formula="$2" head_sha="$3"
  local runs_json run_id artifacts_json bottle_name app_name
  runs_json="$(gh api "repos/${repo}/actions/runs?head_sha=${head_sha}&event=pull_request&status=success&per_page=20" 2>/dev/null)" || return 1
  while IFS= read -r run_id; do
    [ -n "$run_id" ] || continue
    artifacts_json="$(gh api "repos/${repo}/actions/runs/${run_id}/artifacts?per_page=100" 2>/dev/null)" || continue
    bottle_name="$(jq -r --arg prefix "bottle-${formula}-run" \
      '[.artifacts[] | select(.expired == false and (.name | startswith($prefix)))] | sort_by(.created_at) | last | .name // empty' \
      <<< "$artifacts_json")"
    if [ -n "$bottle_name" ]; then
      local run_suffix="${bottle_name#bottle-${formula}-run}"
      app_name="$(jq -r --arg cand "candidate-app-${formula}-run${run_suffix}" --arg plain "app-${formula}-run${run_suffix}" \
        '[.artifacts[] | select(.expired == false and (.name == $cand or .name == $plain))] | sort_by(.name == $cand) | last | .name // empty' \
        <<< "$artifacts_json")"
      printf '%s\t%s\t%s\n' "$run_id" "$bottle_name" "$app_name"
      return 0
    fi
  done < <(jq -r '[.workflow_runs[] | select(.name == "pr-validate" and .conclusion == "success")] | sort_by(.run_number) | reverse | .[].id' <<< "$runs_json")
  return 1
}

stage_main() {
  source "$SCRIPT_DIR/lib.sh"
  source "$SCRIPT_DIR/bottle.sh"

  : "${FORMULA:?FORMULA is required}"
  : "${PROMOTE_FROM_SHA:=}"
  : "${GITHUB_REPOSITORY:=social4hyq/homebrew-core}"

  if [ -z "$PROMOTE_FROM_SHA" ]; then
    emit_not_promoted "no PROMOTE_FROM_SHA supplied"
    return 0
  fi

  local -a candidate_shas=()
  mapfile -t candidate_shas < <(resolve_candidate_shas "$PROMOTE_FROM_SHA" "$GITHUB_REPOSITORY")
  local match="" matched_sha="" sha
  for sha in "${candidate_shas[@]:-}"; do
    [ -n "$sha" ] || continue
    if match="$(find_matching_artifact_run "$GITHUB_REPOSITORY" "$FORMULA" "$sha")"; then
      matched_sha="$sha"
      break
    fi
  done

  if [ -z "$match" ]; then
    emit_not_promoted "no valid staged bottle artifact found for $FORMULA from $PROMOTE_FROM_SHA"
    return 0
  fi

  local run_id bottle_art app_art
  IFS=$'\t' read -r run_id bottle_art app_art <<< "$match"

  # Require app artifact when the formula defines an app-package spec, so we
  # never accidentally publish a bottle without its staged desktop package.
  if [ -f "Resources/$FORMULA/app-package.json" ] && [ -z "$app_art" ]; then
    emit_not_promoted "formula $FORMULA has app-package.json but run $run_id has no $FORMULA app artifact"
    return 0
  fi

  rm -rf bottle-out app-out
  mkdir -p bottle-out
  if ! gh run download "$run_id" --repo "$GITHUB_REPOSITORY" --name "$bottle_art" --dir bottle-out; then
    emit_not_promoted "failed to download artifact $bottle_art from run $run_id"
    return 0
  fi

  local bottle_json
  bottle_json="$(find bottle-out -maxdepth 1 -name '*.bottle*.json' | head -n 1)"
  if [ -z "$bottle_json" ]; then
    rm -rf bottle-out
    emit_not_promoted "downloaded artifact $bottle_art contains no *.bottle*.json"
    return 0
  fi

  if [ -n "$app_art" ]; then
    mkdir -p app-out
    if ! gh run download "$run_id" --repo "$GITHUB_REPOSITORY" --name "$app_art" --dir app-out; then
      rm -rf bottle-out app-out
      emit_not_promoted "failed to download artifact $app_art from run $run_id"
      return 0
    fi
  fi

  local ver base max tag http_code root
  ver="$(bottle_version "$bottle_json")"
  if [ -z "$ver" ]; then
    rm -rf bottle-out app-out
    emit_not_promoted "could not read stable version from $bottle_json"
    return 0
  fi

  base="${FORMULA}-v${ver}"
  max="$(resolve_max_release_revision "$base")" || {
    rm -rf bottle-out app-out
    echo "::error::failed to query existing tags for ${base}-r* on AtomGit" >&2
    return 1
  }
  tag="${base}-r$(( max + 1 ))"
  http_code="$(ag_tag_status "$tag")" || http_code="000"
  case "$http_code" in
    200)
      rm -rf bottle-out app-out
      echo "::error::tag $tag already exists, refusing to reuse (protects published bottles)" >&2
      return 1
      ;;
    404) ;;
    *)
      rm -rf bottle-out app-out
      echo "::error::AtomGit tag check for $tag returned unexpected HTTP $http_code" >&2
      return 1
      ;;
  esac

  root="https://atomgit.com/social4hyq/homebrew-core/releases/download/$tag"
  rewrite_root_url "$bottle_json" "$root"

  echo "::notice::promoted staged $FORMULA $ver from PR head $matched_sha (run $run_id) as $tag"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "promoted=true" >> "$GITHUB_OUTPUT"
    echo "tag=$tag" >> "$GITHUB_OUTPUT"
    echo "source_run_id=$run_id" >> "$GITHUB_OUTPUT"
  fi
}

main() {
  local cmd="${1:-}"
  case "$cmd" in
    rewrite-root-url)
      shift
      rewrite_root_url "$@"
      ;;
    stage)
      shift
      stage_main "$@"
      ;;
    *)
      echo "usage: $0 {stage|rewrite-root-url <bottle-json> <new-root-url>}" >&2
      exit 2
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
