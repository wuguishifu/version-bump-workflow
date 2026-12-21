#!/usr/bin/env bash
# Creates a GitHub release, which also creates its tag, so this should be the last thing a release
# does that can fail: anything before it can be re-run and computes the same version. A stable
# release can then move the vN major tag that action consumers pin to.
#
# Env:
#   TAG             tag to create, e.g. v1.2.3 (required)
#   STABLE          true for a stable release, false for a prerelease (required)
#   FILES           files to attach, one glob per line; each has to match something
#   NOTES_FILE      notes to use; when empty GitHub generates them, starting from the last stable
#                   release for a stable release
#   LATEST          auto | true | false: whether GitHub marks it latest. auto marks stable releases.
#                   Use false when several apps release in one repo. (default: auto)
#   TITLE           release title (default: TAG)
#   TARGET          commit to tag (default: GITHUB_SHA)
#   TAG_PREFIX      prefix in front of X.Y.Z in TAG; may be empty (default: v)
#   MOVE_MAJOR_TAG  true to point <prefix>N at TARGET after a stable release (default: false)
#   REMOTE          git remote to push the major tag to (default: origin)
#   GH_REPO         owner/repo (default: GITHUB_REPOSITORY)
#   GH_TOKEN        token for gh; needs contents: write

set -euo pipefail

TAG=${TAG:-}
STABLE=${STABLE:-}
FILES=${FILES:-}
NOTES_FILE=${NOTES_FILE:-}
LATEST=${LATEST:-auto}
TITLE=${TITLE:-$TAG}
TARGET=${TARGET:-${GITHUB_SHA:-}}
TAG_PREFIX=${TAG_PREFIX-v}
MOVE_MAJOR_TAG=${MOVE_MAJOR_TAG:-false}
REMOTE=${REMOTE:-origin}
export GH_REPO=${GH_REPO:-${GITHUB_REPOSITORY:-}}

if [ -z "$TAG" ] || [ -z "$TARGET" ] || [ -z "$GH_REPO" ]; then
  echo "::error::TAG, TARGET (or GITHUB_SHA) and GH_REPO (or GITHUB_REPOSITORY) are required"
  exit 1
elif [[ ! "$STABLE" =~ ^(true|false)$ ]]; then
  echo "::error::stable must be true or false, not '$STABLE'"
  exit 1
elif [[ ! "$LATEST" =~ ^(auto|true|false)$ ]]; then
  echo "::error::latest must be auto, true or false, not '$LATEST'"
  exit 1
elif [[ ! "$MOVE_MAJOR_TAG" =~ ^(true|false)$ ]]; then
  echo "::error::move-major-tag must be true or false, not '$MOVE_MAJOR_TAG'"
  exit 1
elif [ -n "$NOTES_FILE" ] && [ ! -f "$NOTES_FILE" ]; then
  echo "::error::notes file $NOTES_FILE not found"
  exit 1
fi

VERSION=${TAG#"$TAG_PREFIX"}
if [ "$MOVE_MAJOR_TAG" == "true" ] && [[ "$TAG" != "$TAG_PREFIX"* || ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::moving the major tag needs a ${TAG_PREFIX}X.Y.Z tag, not $TAG"
  exit 1
fi

# expand <glob>: adds the files the glob matches to ASSETS, failing when there are none.
# Directories are skipped, so out/* means the files in out.
expand() {
  # Unquoted so it globs; with IFS empty, a pattern or match with spaces stays one word.
  local IFS=
  local -a matches
  local match found=0
  shopt -s nullglob globstar
  # shellcheck disable=SC2206
  matches=($1)
  shopt -u nullglob globstar
  for match in "${matches[@]}"; do
    if [ -f "$match" ]; then
      ASSETS+=("$match")
      found=1
    fi
  done
  if [ "$found" -eq 0 ]; then
    echo "::error::no files match $1"
    exit 1
  fi
}

ASSETS=()
while IFS= read -r PATTERN; do
  PATTERN=${PATTERN#"${PATTERN%%[![:space:]]*}"}
  PATTERN=${PATTERN%"${PATTERN##*[![:space:]]}"}
  if [ -n "$PATTERN" ]; then
    expand "$PATTERN"
  fi
done <<< "$FILES"

FLAGS=(--target "$TARGET" --title "$TITLE")

if [ "$STABLE" != "true" ]; then
  FLAGS+=(--prerelease)
fi

# A prerelease is never what GitHub's "latest" points at.
if [ "$LATEST" == "true" ] || { [ "$LATEST" == "auto" ] && [ "$STABLE" == "true" ]; }; then
  FLAGS+=(--latest)
else
  FLAGS+=(--latest=false)
fi

if [ -n "$NOTES_FILE" ]; then
  FLAGS+=(--notes-file "$NOTES_FILE")
else
  FLAGS+=(--generate-notes)
  # GitHub starts from the release before this one, which for a stable release is usually a
  # prerelease. Its notes should cover everything since the last stable release instead.
  if [ "$STABLE" == "true" ]; then
    PREVIOUS=$(TAG_PREFIX=$TAG_PREFIX bash "$(dirname "$0")/previous-release.sh")
    echo "Previous stable release: ${PREVIOUS:+$TAG_PREFIX$PREVIOUS}"
    if [ -n "$PREVIOUS" ]; then
      FLAGS+=(--notes-start-tag "$TAG_PREFIX$PREVIOUS")
    fi
  fi
fi

for ASSET in "${ASSETS[@]}"; do
  echo "Attaching $ASSET"
done

URL=$(gh release create "$TAG" "${ASSETS[@]}" "${FLAGS[@]}")
echo "Released $TAG: $URL"

# Last, so a run that fails before this leaves the major tag where it was. The release above
# already made the X.Y.Z tag, so running this again releases the next version.
MAJOR_TAG=""
if [ "$MOVE_MAJOR_TAG" == "true" ] && [ "$STABLE" == "true" ]; then
  MAJOR_TAG="${TAG_PREFIX}${VERSION%%.*}"
  git fetch --quiet --no-tags "$REMOTE" "$TARGET" 2> /dev/null || true
  git tag -f "$MAJOR_TAG" "$TARGET"
  git push --quiet -f "$REMOTE" "refs/tags/$MAJOR_TAG"
  echo "Moved $MAJOR_TAG to $TARGET"
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "url=$URL"
    echo "major-tag=$MAJOR_TAG"
  } >> "$GITHUB_OUTPUT"
fi
