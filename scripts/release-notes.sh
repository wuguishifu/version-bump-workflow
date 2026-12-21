#!/usr/bin/env bash
# Writes release notes to a file. A stable release lists the pull requests merged since the last
# stable release (or every one, for the first); a prerelease only says what it was built from.
#
# A pull request is in a release when the commit it merged as is in the range, so squash, merge and
# rebase merges all count. Pull requests are listed once and matched against the commits rather than
# looked up per commit, which would take a request each.
#
# Env:
#   STABLE        true for a stable release, false for a prerelease (required)
#   TAG_PREFIX    tag prefix the releases use; may be empty (default: v)
#   LABEL         only list pull requests with this label, e.g. one per app in a monorepo
#   BASE_BRANCH   branch the pull requests were merged into (default: main)
#   FOOTER        markdown to add after the list, e.g. where the image is
#   SHA           commit being released (default: GITHUB_SHA, else HEAD)
#   NOTES_PATH    file to write (default: $RUNNER_TEMP/release-notes.md, else a temp file)
#   REMOTE        git remote to fetch history from (default: origin)
#   GH_REPO       owner/repo (default: GITHUB_REPOSITORY)
#   GH_TOKEN      token for gh; needs pull-requests: read

set -euo pipefail

STABLE=${STABLE:-}
TAG_PREFIX=${TAG_PREFIX-v}
LABEL=${LABEL:-}
BASE_BRANCH=${BASE_BRANCH:-main}
FOOTER=${FOOTER:-}
SHA=${SHA:-${GITHUB_SHA:-}}
REMOTE=${REMOTE:-origin}
export GH_REPO=${GH_REPO:-${GITHUB_REPOSITORY:-}}

if [ -z "${NOTES_PATH:-}" ]; then
  if [ -n "${RUNNER_TEMP:-}" ]; then
    NOTES_PATH="$RUNNER_TEMP/release-notes.md"
  else
    NOTES_PATH=$(mktemp)
  fi
fi

if [[ ! "$STABLE" =~ ^(true|false)$ ]]; then
  echo "::error::stable must be true or false, not '$STABLE'"
  exit 1
fi

if [ -z "$SHA" ]; then
  SHA=$(git rev-parse HEAD)
fi

CHANGES=""
PREVIOUS_VERSION=""
PREVIOUS_TAG=""

if [ "$STABLE" == "true" ]; then
  if ! git rev-parse --git-dir > /dev/null 2>&1; then
    echo "::error::check out the repository before writing a stable release's notes"
    exit 1
  fi

  PREVIOUS_VERSION=$(TAG_PREFIX=$TAG_PREFIX bash "$(dirname "$0")/previous-release.sh")

  # The range needs the history back to the previous release, which a shallow checkout lacks.
  if [ "$(git rev-parse --is-shallow-repository)" == "true" ]; then
    echo "Fetching history"
    git fetch --quiet --unshallow "$REMOTE"
  fi

  if [ -n "$PREVIOUS_VERSION" ]; then
    PREVIOUS_TAG="${TAG_PREFIX}${PREVIOUS_VERSION}"
    git fetch --quiet --no-tags "$REMOTE" "+refs/tags/$PREVIOUS_TAG:refs/tags/$PREVIOUS_TAG"
    RANGE="refs/tags/$PREVIOUS_TAG..$SHA"
    HEADING="Changes since $PREVIOUS_TAG"
  else
    RANGE="$SHA"
    HEADING="Changes"
  fi
  echo "Previous stable release: ${PREVIOUS_TAG:-none}"

  COMMITS=$(mktemp)
  trap 'rm -f "$COMMITS"' EXIT
  git rev-list "$RANGE" > "$COMMITS"

  LABEL_ARGS=()
  if [ -n "$LABEL" ]; then
    LABEL_ARGS=(--label "$LABEL")
  fi

  CHANGES=$(
    gh pr list --state merged --base "$BASE_BRANCH" "${LABEL_ARGS[@]}" --limit 1000 \
      --json number,title,mergeCommit |
      jq -r --rawfile commits "$COMMITS" '
        ($commits | split("\n") | map(select(. != "") | {(.): true}) | add // {}) as $in
        | map(select($in[.mergeCommit.oid // ""])) | sort_by(.number)
        | .[] | "- \(.title) (#\(.number))"'
  )

  if [ -z "$CHANGES" ]; then
    CHANGES="No pull requests${LABEL:+ labeled $LABEL} were merged."
  fi
fi

{
  if [ "$STABLE" == "true" ]; then
    echo "## $HEADING"
    echo
    echo "$CHANGES"
    echo
  fi
  if [ -n "$FOOTER" ]; then
    echo "$FOOTER"
    echo
  fi
  echo "Built from $SHA."
} > "$NOTES_PATH"

cat "$NOTES_PATH"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "path=$NOTES_PATH"
    echo "previous-version=$PREVIOUS_VERSION"
    echo "previous-tag=$PREVIOUS_TAG"
  } >> "$GITHUB_OUTPUT"
fi
