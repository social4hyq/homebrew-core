#!/usr/bin/env bash
# Open one PR per formula that pins the electron-ohos release when a newer
# release is published. The pin moves and the formula's revision goes up by
# one, so the formula's version stays the upstream app's own.
#
# Runs on the runner host: no OHOS container, no brew.
source "$(dirname "$0")/lib.sh"

: "${GITHUB_TOKEN:?GITHUB_TOKEN env var required}"

REPO="social4hyq/homebrew-core"
RELEASES="https://gitcode.com/api/v5/repos/CPF-Electron/Electron/releases?per_page=100"

git config --global user.name "github-actions[bot]"
git config --global user.email "github-actions[bot]@users.noreply.github.com"
echo "### electron bump" >> "$GITHUB_STEP_SUMMARY"

# Pick the newest non-prerelease release that carries a -release.zip asset.
ASSETS=$(curl -fsSL --retry 3 --max-time 120 "$RELEASES" | jq -c '
  [ .[] | select(.prerelease != true)
        | . as $release
        | .assets[]?
        | select(.name | endswith("-release.zip"))
        | {tag: $release.tag_name, name, url: .browser_download_url, digest} ]
  | sort_by([.tag | ltrimstr("v") | split(".") | map(tonumber? // 0)], .name)')
ASSET=$(jq -c 'last // empty' <<< "$ASSETS")
if [ -z "$ASSET" ]; then
  echo "::error::no electron-ohos release carries a -release.zip asset"
  echo "- ❌ no electron-ohos release asset found" >> "$GITHUB_STEP_SUMMARY"
  exit 1
fi
eval "$(jq -r '@sh "TAG=\(.tag) NAME=\(.name) URL=\(.url) DIGEST=\(.digest // "")"' <<< "$ASSET")"

# The release metadata carries the asset digest, so the zip is only downloaded
# when a bump is actually needed.
SHA256="${DIGEST#sha256:}"

# Every formula that references the electron-ohos download, whether the zip is
# its stable url or a resource.
PIN_RE='https://gitcode\.com/CPF-Electron/Electron/releases/download/[^"]+'
mapfile -t FORMULAS < <(grep -lE "$PIN_RE" Formula/*/*.rb | sort)

CURRENT=$(grep -ohE "$PIN_RE" "${FORMULAS[@]}" | sort -u)
if [ "$(wc -l <<< "$CURRENT")" -ne 1 ]; then
  echo "::error::formulae disagree on the electron-ohos pin: $CURRENT"
  echo "- ❌ electron-ohos pins disagree, fix that first" >> "$GITHUB_STEP_SUMMARY"
  exit 1
fi
CURRENT_URL="$CURRENT"

if [ "$CURRENT_URL" = "$URL" ]; then
  echo "electron-ohos is already at $NAME." >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi
if [ ${#SHA256} -ne 64 ]; then
  SHA256=$(curl -fsSL --retry 3 "$URL" | sha256sum | cut -d" " -f1)
fi
echo "electron-ohos $CURRENT_URL -> $URL (sha256 ${SHA256:0:12}…)" >> "$GITHUB_STEP_SUMMARY"

# The zip's inner tarball is named after the Chromium version
# (libelectron_144.tar.gz). The release metadata does not publish that name,
# so read it from the zip's central directory.
curl -fsSL --retry 3 --max-time 1800 "$URL" -o "$RUNNER_TEMP/electron-ohos.zip"
TARBALL=$(unzip -Z1 "$RUNNER_TEMP/electron-ohos.zip" | grep -m1 "^libelectron_[0-9]*\.tar\.gz$")
if [ -z "$TARBALL" ]; then
  echo "::error::$NAME carries no libelectron_<n>.tar.gz"
  echo "- ❌ $NAME carries no libelectron_<n>.tar.gz" >> "$GITHUB_STEP_SUMMARY"
  exit 1
fi
echo "inner tarball: $TARBALL" >> "$GITHUB_STEP_SUMMARY"

# The digest of the asset the formulae pin today, from the same release list.
CURRENT_SHA256=$(jq -r --arg url "$CURRENT_URL" '
  map(select(.url == $url)) | first | .digest // "" | ltrimstr("sha256:")' <<< "$ASSETS")
if [ ${#CURRENT_SHA256} -ne 64 ]; then
  echo "::error::the release list has no digest for the pinned asset $CURRENT_URL"
  echo "- ❌ no digest for the pinned asset" >> "$GITHUB_STEP_SUMMARY"
  exit 1
fi

for FORMULA_PATH in "${FORMULAS[@]}"; do
  FORMULA=$(basename "$FORMULA_PATH" .rb)
  git checkout -q main
  REVISION=$(sed -n 's/^  revision \([0-9]\+\)$/\1/p' "$FORMULA_PATH")
  VERSION=$(sed -n 's/^  version "\(.*\)"$/\1/p' "$FORMULA_PATH")
  BRANCH="electron-${NAME%-release.zip}/$FORMULA"
  OPEN=$(gh pr list --repo "$REPO" --head "$BRANCH" --state open --json number --jq '.[0].number // empty')
  if [ -n "$OPEN" ]; then
    echo "- ⏭️ $FORMULA: PR already open: #$OPEN" >> "$GITHUB_STEP_SUMMARY"
    continue
  fi

  git checkout -q -B "$BRANCH" origin/main
  sed -i "s|$CURRENT_URL|$URL|" "$FORMULA_PATH"
  sed -i "s|\"${CURRENT_SHA256}\"|\"$SHA256\"|g" "$FORMULA_PATH"
  sed -i "s|\"libelectron_[0-9]*\.tar\.gz\"|\"$TARBALL\"|" "$FORMULA_PATH"
  if [ -n "$REVISION" ]; then
    sed -i "s|^  revision $REVISION\$|  revision $((REVISION + 1))|" "$FORMULA_PATH"
  else
    sed -i '/^  license /a\  revision 1' "$FORMULA_PATH"
  fi

  if ! grep -qF "\"$SHA256\"" "$FORMULA_PATH" || ! grep -qF "$URL" "$FORMULA_PATH"; then
    echo "::error::$FORMULA: the edit did not apply"
    echo "- ❌ $FORMULA: edit did not apply" >> "$GITHUB_STEP_SUMMARY"
    continue
  fi
  if ! git diff --quiet; then
    git commit -q -am "$FORMULA: revision bump (refresh the Electron runtime)"
    # The token goes to this one push only; nothing is written to a gitconfig.
    if ! git push -u "https://x-access-token:${GITHUB_TOKEN}@github.com/${REPO}.git" "$BRANCH"; then
      echo "::error::$FORMULA: push failed" >> "$GITHUB_STEP_SUMMARY"
      continue
    fi
    PR_URL=$(gh pr create --repo "$REPO" --base main --head "$BRANCH" \
      --title "$FORMULA: revision bump (refresh the Electron runtime)" \
      --body "electron-ohos moves to ${NAME} (${URL}). The app version stays ${VERSION:-$(basename "$FORMULA_PATH" .rb)}. CI builds a new bottle; a person merges after checking the app on a device.")
    echo "- ✅ $FORMULA: ${PR_URL}" >> "$GITHUB_STEP_SUMMARY"
  fi
done
git checkout -q main
