#!/usr/bin/env bash
# Decides which track a release is on and computes its version. A stable release bumps by
# STABLE_BUMP_TYPE and has to come from STABLE_BRANCH; a prerelease always bumps the patch.
#
# Env:
#   STABLE             true for a stable release, false for a prerelease (required)
#   STABLE_BUMP_TYPE   major | minor | patch, for a stable release (default: minor)
#   STABLE_BRANCH      branch stable releases must be made from; empty allows any (default: main)
#   GITHUB_REF         ref the run is on, e.g. refs/heads/main (set by GitHub Actions)
#   TAG_PREFIX, INITIAL_VERSION, REMOTE  passed on to version-bump.sh

set -euo pipefail

STABLE=${STABLE:-}
STABLE_BUMP_TYPE=${STABLE_BUMP_TYPE:-minor}
STABLE_BRANCH=${STABLE_BRANCH-main}
REF=${GITHUB_REF:-}

case "$STABLE" in
  true)
    if [ -n "$STABLE_BRANCH" ] && [ "$REF" != "refs/heads/$STABLE_BRANCH" ]; then
      echo "::error::stable releases are made from $STABLE_BRANCH, not ${REF#refs/heads/}"
      exit 1
    fi
    BUMP_TYPE=$STABLE_BUMP_TYPE
    PRERELEASE=false
    ;;
  false)
    BUMP_TYPE="patch"
    PRERELEASE=true
    ;;
  *)
    echo "::error::stable must be true or false, not '$STABLE'"
    exit 1
    ;;
esac

echo "Track: $([ "$STABLE" == "true" ] && echo stable || echo prerelease) ($BUMP_TYPE bump)"
BUMP_TYPE=$BUMP_TYPE bash "$(dirname "$0")/version-bump.sh"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "stable=$STABLE"
    echo "prerelease=$PRERELEASE"
    echo "bump-type=$BUMP_TYPE"
  } >> "$GITHUB_OUTPUT"
fi
