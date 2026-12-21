#!/usr/bin/env bash
# Prints the version (without the prefix) of the latest stable GitHub release whose tag is exactly
# <prefix>X.Y.Z, or nothing if there's none. Drafts and prereleases don't count, so this is what a
# stable release's notes start from.
#
# Env:
#   TAG_PREFIX  tag prefix, e.g. "v" or "topaz-v"; may be empty (default: v)
#   GH_REPO     owner/repo (default: GITHUB_REPOSITORY)
#   GH_TOKEN    token for gh

set -euo pipefail

TAG_PREFIX=${TAG_PREFIX-v}
export GH_REPO=${GH_REPO:-${GITHUB_REPOSITORY:-}}

if [ -z "$GH_REPO" ]; then
  echo "Error: GH_REPO or GITHUB_REPOSITORY is required." >&2
  exit 1
fi

gh api --paginate "repos/$GH_REPO/releases?per_page=100" \
  --jq '.[] | select((.draft or .prerelease) | not) | .tag_name' |
  while read -r tag; do
    if [[ "$tag" == "$TAG_PREFIX"* && "${tag#"$TAG_PREFIX"}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "${tag#"$TAG_PREFIX"}"
    fi
  done |
  sort -t. -k1,1nr -k2,2nr -k3,3nr |
  head -1
