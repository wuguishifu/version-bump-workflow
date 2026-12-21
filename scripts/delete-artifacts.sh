#!/usr/bin/env bash
# Deletes a workflow run's artifacts, e.g. builds that only carried files from one job to another,
# once they've been released. Run it only after everything succeeded, so "Re-run failed jobs" still
# has the builds otherwise.
#
# Env:
#   PREFIXES  name prefixes of the artifacts to delete, one per line; empty deletes every one
#   RUN_ID    workflow run whose artifacts to delete (default: GITHUB_RUN_ID)
#   GH_REPO   owner/repo (default: GITHUB_REPOSITORY)
#   GH_TOKEN  token for gh; needs actions: write

set -euo pipefail

PREFIXES=${PREFIXES:-}
RUN_ID=${RUN_ID:-${GITHUB_RUN_ID:-}}
export GH_REPO=${GH_REPO:-${GITHUB_REPOSITORY:-}}

if [ -z "$RUN_ID" ] || [ -z "$GH_REPO" ]; then
  echo "::error::RUN_ID (or GITHUB_RUN_ID) and GH_REPO (or GITHUB_REPOSITORY) are required"
  exit 1
fi

PREFIX_JSON=$(printf '%s\n' "$PREFIXES" | jq -Rsc 'split("\n") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))')

# Listed in full first, so a failure to list fails the run instead of deleting nothing.
ARTIFACTS=$(
  gh api --paginate "repos/$GH_REPO/actions/runs/$RUN_ID/artifacts" --jq '.artifacts[]' |
    jq -r --argjson prefixes "$PREFIX_JSON" '
      select($prefixes == [] or (.name as $name | any($prefixes[]; . as $p | $name | startswith($p))))
      | "\(.id) \(.name)"'
)

COUNT=0
while read -r ID NAME; do
  [ -z "$ID" ] && continue
  echo "Deleting $NAME"
  gh api -X DELETE "repos/$GH_REPO/actions/artifacts/$ID"
  COUNT=$((COUNT + 1))
done <<< "$ARTIFACTS"

echo "Deleted $COUNT artifact(s)"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "deleted=$COUNT" >> "$GITHUB_OUTPUT"
fi
