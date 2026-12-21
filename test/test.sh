#!/usr/bin/env bash
# Runs the scripts against a throwaway bare-repo remote. Usage: test/test.sh

set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")/../scripts" && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

FAILURES=0

# expect <name> <expected> <actual>
expect() {
  if [ "$2" == "$3" ]; then
    echo "  ok: $1"
  else
    echo "  FAIL: $1: expected '$2', got '$3'"
    FAILURES=$((FAILURES + 1))
  fi
}

# output <key>: reads a key from the last run's GITHUB_OUTPUT
output() {
  grep "^$1=" "$GITHUB_OUTPUT" | tail -1 | cut -d= -f2-
}

# bump [ENV=value ...]: runs version-bump.sh in the clone with fresh outputs
bump() {
  : > "$GITHUB_OUTPUT"
  (cd "$WORK/clone" && env "$@" bash "$SCRIPTS/version-bump.sh" > /dev/null)
}

export GITHUB_OUTPUT="$WORK/output"

git init -q --bare "$WORK/remote.git"
git clone -q "$WORK/remote.git" "$WORK/clone" 2> /dev/null
git -C "$WORK/clone" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$WORK/clone" push -q origin HEAD

echo "version-bump: no tags"
bump BUMP_TYPE=major
expect "major from default initial" "1.0.0" "$(output version)"
expect "tag" "v1.0.0" "$(output tag)"
expect "previous-version empty" "" "$(output previous-version)"
expect "previous-tag empty" "" "$(output previous-tag)"
bump INITIAL_VERSION=1.0.0
expect "patch from initial 1.0.0" "1.0.1" "$(output version)"

for tag in v1 v99 v1.2.3 v1.9.9 v1.10.0 v2.0.0-beta vfoo topaz-v9.0.0 topaz-v9.1.3 1.5.0; do
  git -C "$WORK/clone" tag "$tag"
done
git -C "$WORK/clone" push -q origin --tags

echo "version-bump: with tags"
bump
expect "patch picks numerically highest, ignores major, pre-release and other-prefix tags" "1.10.1" "$(output version)"
expect "previous-tag" "v1.10.0" "$(output previous-tag)"
expect "previous-version" "1.10.0" "$(output previous-version)"
bump BUMP_TYPE=minor
expect "minor" "1.11.0" "$(output version)"
bump BUMP_TYPE=major
expect "major" "2.0.0" "$(output version)"
bump TAG_PREFIX=topaz-v BUMP_TYPE=minor
expect "custom prefix" "9.2.0" "$(output version)"
expect "custom prefix tag" "topaz-v9.2.0" "$(output tag)"
bump TAG_PREFIX=
expect "empty prefix" "1.5.1" "$(output version)"
expect "empty prefix tag" "1.5.1" "$(output tag)"
bump TAG_PREFIX=ruby-v
expect "unused prefix falls back to initial" "0.0.1" "$(output version)"

echo "version-bump: invalid input"
if bump BUMP_TYPE=huge 2> /dev/null; then
  expect "invalid bump type fails" "failure" "success"
else
  expect "invalid bump type fails" "failure" "failure"
fi
if bump INITIAL_VERSION=1.0 2> /dev/null; then
  expect "invalid initial version fails" "failure" "success"
else
  expect "invalid initial version fails" "failure" "failure"
fi

echo "set-package-version"
cat > "$WORK/package.json" << 'EOF'
{
  "name": "demo",
  "version": "0.0.0",
  "engines": {
    "version": "untouched"
  }
}
EOF
VERSION=3.4.5 PACKAGE_JSON="$WORK/package.json" bash "$SCRIPTS/set-package-version.sh" > /dev/null
expect "top-level version updated" '  "version": "3.4.5",' "$(sed -n 3p "$WORK/package.json")"
expect "nested version untouched" '    "version": "untouched"' "$(sed -n 5p "$WORK/package.json")"
echo '{ "name": "no-version" }' > "$WORK/bad.json"
if VERSION=1.0.0 PACKAGE_JSON="$WORK/bad.json" bash "$SCRIPTS/set-package-version.sh" > /dev/null; then
  expect "missing version field fails" "failure" "success"
else
  expect "missing version field fails" "failure" "failure"
fi

echo "docker-image"
SHA=$(git -C "$WORK/clone" rev-parse --short=8 HEAD)
: > "$GITHUB_OUTPUT"
(cd "$WORK/clone" && VERSION=topaz-v1.2.3 IMAGE=Owner/Repo/topaz bash "$SCRIPTS/docker-image.sh" > /dev/null)
expect "tag" "topaz-v1.2.3-$SHA" "$(output tag)"
expect "image (lowercased)" "ghcr.io/owner/repo/topaz:topaz-v1.2.3-$SHA" "$(output image)"
expect "image-latest" "ghcr.io/owner/repo/topaz:latest" "$(output image-latest)"
expect "image-name" "ghcr.io/owner/repo/topaz" "$(output image-name)"

# fails <name> <command...>: expects the command to fail
fails() {
  local name=$1
  shift
  if "$@" > /dev/null 2>&1; then
    expect "$name" "failure" "success"
  else
    expect "$name" "failure" "failure"
  fi
}

echo "plan-release"
plan() {
  : > "$GITHUB_OUTPUT"
  (cd "$WORK/clone" && env GITHUB_REF=refs/heads/main "$@" bash "$SCRIPTS/plan-release.sh" > /dev/null)
}
plan STABLE=false STABLE_BUMP_TYPE=major
expect "prerelease bumps patch whatever the bump type" "1.10.1" "$(output version)"
expect "prerelease output" "true" "$(output prerelease)"
expect "stable output" "false" "$(output stable)"
expect "bump-type output" "patch" "$(output bump-type)"
plan STABLE=true STABLE_BUMP_TYPE=major
expect "stable bumps by the bump type" "2.0.0" "$(output version)"
expect "stable tag" "v2.0.0" "$(output tag)"
expect "stable prerelease output" "false" "$(output prerelease)"
plan STABLE=true STABLE_BUMP_TYPE=
expect "stable with an empty bump type bumps minor" "1.11.0" "$(output version)"
plan STABLE=true TAG_PREFIX=topaz-v
expect "stable passes the prefix on" "topaz-v9.2.0" "$(output tag)"
fails "stable from another branch fails" plan STABLE=true GITHUB_REF=refs/heads/feat/x
plan STABLE=true STABLE_BRANCH= GITHUB_REF=refs/heads/feat/x
expect "empty stable-branch allows any branch" "1.11.0" "$(output version)"
fails "invalid stable fails" plan STABLE=yes

# A fake gh that answers from JSON files in $FAKE_GH and logs every call.
export FAKE_GH="$WORK/gh"
mkdir -p "$FAKE_GH" "$WORK/bin"
cat > "$WORK/bin/gh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >> "$FAKE_GH/log"
case "$1" in
  api)
    shift
    method=GET jqf=. endpoint=
    while [ $# -gt 0 ]; do
      case "$1" in
        --paginate) shift ;;
        --jq) jqf=$2; shift 2 ;;
        -X) method=$2; shift 2 ;;
        *) endpoint=$1; shift ;;
      esac
    done
    case "$method $endpoint" in
      "GET repos/"*"/releases?"*) jq -rc "$jqf" "$FAKE_GH/releases.json" ;;
      "GET repos/"*"/actions/runs/"*"/artifacts") jq -rc "$jqf" "$FAKE_GH/artifacts.json" ;;
      "DELETE repos/"*"/actions/artifacts/"*) ;;
      *) echo "fake gh: unexpected api $method $endpoint" >&2; exit 1 ;;
    esac
    ;;
  pr)
    label=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --label) label=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    jq -c --arg label "$label" \
      '[.[] | select($label == "" or (.labels | index($label)))] | map(del(.labels))' \
      "$FAKE_GH/prs.json"
    ;;
  release)
    echo "https://github.com/o/r/releases/tag/$3"
    ;;
  *)
    echo "fake gh: unexpected $*" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH"
export GH_REPO=o/r

# A repo where v1.0.0 is the last stable release and v1.0.1 a later prerelease.
git init -q --bare "$WORK/notes.git"
git clone -q "$WORK/notes.git" "$WORK/notes" 2> /dev/null
commit() {
  git -C "$WORK/notes" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"
  git -C "$WORK/notes" rev-parse HEAD
}
C1=$(commit one)
git -C "$WORK/notes" tag v1.0.0
C2=$(commit two)
C3=$(commit three)
git -C "$WORK/notes" tag v1.0.1
C4=$(commit four)
git -C "$WORK/notes" push -q origin HEAD --tags 2> /dev/null

cat > "$FAKE_GH/releases.json" << 'EOF'
[
  {"tag_name": "v3.0.0", "draft": true, "prerelease": false},
  {"tag_name": "v2.0.0-beta", "draft": false, "prerelease": false},
  {"tag_name": "topaz-v9.0.0", "draft": false, "prerelease": false},
  {"tag_name": "v1.0.1", "draft": false, "prerelease": true},
  {"tag_name": "v1.0.0", "draft": false, "prerelease": false},
  {"tag_name": "v0.9.0", "draft": false, "prerelease": false}
]
EOF
jq -n --arg c1 "$C1" --arg c2 "$C2" --arg c3 "$C3" --arg c4 "$C4" '[
  {number: 1, title: "one", mergeCommit: {oid: $c1}, labels: []},
  {number: 4, title: "four", mergeCommit: {oid: $c4}, labels: ["app:x"]},
  {number: 2, title: "two", mergeCommit: {oid: $c2}, labels: ["app:x"]},
  {number: 3, title: "three", mergeCommit: {oid: $c3}, labels: []},
  {number: 5, title: "elsewhere", mergeCommit: {oid: "0000000000000000000000000000000000000000"}, labels: []},
  {number: 6, title: "no merge commit", mergeCommit: null, labels: []}
]' > "$FAKE_GH/prs.json"

echo "previous-release"
expect "latest stable exact tag" "1.0.0" "$(bash "$SCRIPTS/previous-release.sh")"
expect "other prefix" "9.0.0" "$(TAG_PREFIX=topaz-v bash "$SCRIPTS/previous-release.sh")"
expect "no releases with the prefix" "" "$(TAG_PREFIX=ruby-v bash "$SCRIPTS/previous-release.sh")"

echo "release-notes"
git clone -q --depth 1 "file://$WORK/notes.git" "$WORK/shallow" 2> /dev/null
# notes [ENV=value ...]: writes notes for C4 from the shallow clone and prints them
notes() {
  : > "$GITHUB_OUTPUT"
  (cd "$WORK/shallow" && env SHA="$C4" NOTES_PATH="$WORK/notes.md" "$@" bash "$SCRIPTS/release-notes.sh" > /dev/null) || return
  cat "$WORK/notes.md"
}
expect "prerelease" "Built from $C4." "$(notes STABLE=false)"
expect "prerelease with footer" "$(printf 'Image: x\n\nBuilt from %s.' "$C4")" "$(notes STABLE=false FOOTER='Image: x')"
expect "stable lists PRs since the last stable release, from a shallow clone" \
  "$(printf '## Changes since v1.0.0\n\n- two (#2)\n- three (#3)\n- four (#4)\n\nBuilt from %s.' "$C4")" \
  "$(notes STABLE=true)"
expect "previous-tag" "v1.0.0" "$(output previous-tag)"
expect "previous-version" "1.0.0" "$(output previous-version)"
expect "path" "$WORK/notes.md" "$(output path)"
expect "stable with a label" \
  "$(printf '## Changes since v1.0.0\n\n- two (#2)\n- four (#4)\n\nFooter\n\nBuilt from %s.' "$C4")" \
  "$(notes STABLE=true LABEL=app:x FOOTER=Footer)"
expect "first stable release lists every PR" \
  "$(printf '## Changes\n\n- one (#1)\n- two (#2)\n- three (#3)\n- four (#4)\n\nBuilt from %s.' "$C4")" \
  "$(notes STABLE=true TAG_PREFIX=ruby-v)"
expect "previous-tag empty for a first release" "" "$(output previous-tag)"
expect "nothing merged" \
  "$(printf '## Changes since v1.0.0\n\nNo pull requests labeled none were merged.\n\nBuilt from %s.' "$C4")" \
  "$(notes STABLE=true LABEL=none)"
fails "invalid stable fails" notes STABLE=1

echo "create-release"
mkdir -p "$WORK/notes/out/sub"
touch "$WORK/notes/out/a.tar.gz" "$WORK/notes/out/my app setup.exe" "$WORK/notes/out/sub/b.sha256"
echo "notes" > "$WORK/notes.md"
# release [ENV=value ...]: runs create-release.sh in the full clone and prints the gh call it made
release() {
  : > "$GITHUB_OUTPUT"
  : > "$FAKE_GH/log"
  (cd "$WORK/notes" && env TARGET="$C4" "$@" bash "$SCRIPTS/create-release.sh" > /dev/null) || return
  grep '^gh release' "$FAKE_GH/log"
}
expect "prerelease" \
  "gh release create v1.0.2 --target $C4 --title v1.0.2 --prerelease --latest=false --generate-notes" \
  "$(release TAG=v1.0.2 STABLE=false MOVE_MAJOR_TAG=true)"
expect "prerelease leaves the major tag alone" "" "$(git -C "$WORK/notes" ls-remote --tags origin v1)"
expect "stable with files and a notes file" \
  "gh release create v1.1.0 out/a.tar.gz out/my app setup.exe out/sub/b.sha256 --target $C4 --title Notes test --latest --notes-file $WORK/notes.md" \
  "$(release TAG=v1.1.0 STABLE=true TITLE='Notes test' NOTES_FILE="$WORK/notes.md" FILES=$'out/*\n  out/**/*.sha256  \n')"
expect "stable generated notes start at the last stable release" \
  "gh release create v1.1.0 --target $C4 --title v1.1.0 --latest --generate-notes --notes-start-tag v1.0.0" \
  "$(release TAG=v1.1.0 STABLE=true)"
expect "url" "https://github.com/o/r/releases/tag/v1.1.0" "$(output url)"
expect "latest=false for a stable release" \
  "gh release create app-v1.1.0 --target $C4 --title app-v1.1.0 --latest=false --generate-notes" \
  "$(release TAG=app-v1.1.0 TAG_PREFIX=app-v STABLE=true LATEST=false)"
release TAG=v1.1.0 STABLE=true MOVE_MAJOR_TAG=true > /dev/null
expect "major tag moved" "$C4" "$(git -C "$WORK/notes" ls-remote --tags origin refs/tags/v1 | cut -f1)"
expect "major-tag output" "v1" "$(output major-tag)"
git -C "$WORK/notes" push -q -f origin "$C1:refs/tags/v1" 2> /dev/null
release TAG=v1.2.0 STABLE=true MOVE_MAJOR_TAG=true > /dev/null
expect "major tag moved again" "$C4" "$(git -C "$WORK/notes" ls-remote --tags origin refs/tags/v1 | cut -f1)"
fails "unmatched glob fails" release TAG=v1.1.0 STABLE=true FILES=out/nothing-*
fails "a glob of only directories fails" release TAG=v1.1.0 STABLE=true FILES=out/su*
fails "major tag needs an X.Y.Z tag" release TAG=v1.1 STABLE=true MOVE_MAJOR_TAG=true
fails "invalid latest fails" release TAG=v1.1.0 STABLE=true LATEST=yes
fails "missing notes file fails" release TAG=v1.1.0 STABLE=true NOTES_FILE=nope.md

echo "delete-artifacts"
cat > "$FAKE_GH/artifacts.json" << 'EOF'
{"artifacts": [
  {"id": 1, "name": "vapor-build-linux-amd64"},
  {"id": 2, "name": "vapor-build-linux-arm64"},
  {"id": 3, "name": "coverage"},
  {"id": 4, "name": "tauri-update-signatures-app-windows"}
]}
EOF
# deleted [ENV=value ...]: prints the ids of the artifacts deleted
deleted() {
  : > "$GITHUB_OUTPUT"
  : > "$FAKE_GH/log"
  env RUN_ID=9 "$@" bash "$SCRIPTS/delete-artifacts.sh" > /dev/null || return
  sed -n 's|^gh api -X DELETE repos/o/r/actions/artifacts/||p' "$FAKE_GH/log" | tr '\n' ' '
}
expect "by prefixes" "1 2 4 " "$(deleted PREFIXES=$'vapor-build-\n  tauri-update-signatures-\n')"
expect "deleted output" "3" "$(output deleted)"
expect "no prefix deletes all" "1 2 3 4 " "$(deleted)"
expect "no match deletes nothing" "" "$(deleted PREFIXES=nothing)"

echo "set-cargo-version"
CARGO="$WORK/cargo"
mkdir -p "$CARGO/crate" "$CARGO/ws/crates/app" "$CARGO/ws/crates/inline" "$CARGO/lonely"
cat > "$CARGO/crate/Cargo.toml" << 'EOF'
[package]
name = "crate"
version = "0.1.0" # set by CI

[dependencies.foo]
version = "2"
EOF
cat > "$CARGO/ws/Cargo.toml" << 'EOF'
[workspace]
members = ["crates/*"]

[workspace.package]
edition = "2021"
version = "0.0.0"

[workspace.dependencies]
serde = { version = "1" }
EOF
printf '[package]\nname = "app"\nversion.workspace = true\n' > "$CARGO/ws/crates/app/Cargo.toml"
printf '[package]\nname = "inline"\nversion = { workspace = true }\n' > "$CARGO/ws/crates/inline/Cargo.toml"
printf '[package]\nname = "lonely"\nversion.workspace = true\n' > "$CARGO/lonely/Cargo.toml"
cargo_version() {
  : > "$GITHUB_OUTPUT"
  VERSION=$1 MANIFEST=$2 bash "$SCRIPTS/set-cargo-version.sh" > /dev/null
}
cargo_version 1.2.3 "$CARGO/crate/Cargo.toml"
expect "package version, comment kept" 'version = "1.2.3" # set by CI' "$(sed -n 3p "$CARGO/crate/Cargo.toml")"
expect "dependency version untouched" 'version = "2"' "$(sed -n 6p "$CARGO/crate/Cargo.toml")"
expect "section output" "[package]" "$(output section)"
cargo_version 2.0.0 "$CARGO/ws/crates/app/Cargo.toml"
expect "inherited version sets the workspace's" 'version = "2.0.0"' "$(sed -n 6p "$CARGO/ws/Cargo.toml")"
expect "path output" "$CARGO/ws/Cargo.toml" "$(output path)"
expect "workspace section output" "[workspace.package]" "$(output section)"
expect "workspace dependency untouched" 'serde = { version = "1" }' "$(sed -n 9p "$CARGO/ws/Cargo.toml")"
expect "member untouched" 'version.workspace = true' "$(sed -n 3p "$CARGO/ws/crates/app/Cargo.toml")"
cargo_version 2.1.0 "$CARGO/ws/crates/inline/Cargo.toml"
expect "inline-table inheritance" 'version = "2.1.0"' "$(sed -n 6p "$CARGO/ws/Cargo.toml")"
cargo_version 2.2.0 "$CARGO/ws/Cargo.toml"
expect "virtual workspace" 'version = "2.2.0"' "$(sed -n 6p "$CARGO/ws/Cargo.toml")"
fails "inheriting with no workspace fails" cargo_version 1.0.0 "$CARGO/lonely/Cargo.toml"
printf '[package]\nname = "none"\n' > "$CARGO/none.toml"
fails "no version fails" cargo_version 1.0.0 "$CARGO/none.toml"
fails "invalid version fails" cargo_version '1.0.0"' "$CARGO/crate/Cargo.toml"

echo
if [ "$FAILURES" -gt 0 ]; then
  echo "$FAILURES failure(s)"
  exit 1
fi
echo "All tests passed"
