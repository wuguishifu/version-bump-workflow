#!/usr/bin/env bash
# Sets the version a Cargo crate builds with, in place, leaving the rest of the file untouched.
#
# That's the manifest's [package] version, unless it inherits the workspace's (version.workspace =
# true), in which case it's the [workspace.package] version in the nearest Cargo.toml above it with a
# [workspace] table. A manifest with no [package], like a virtual workspace's, has its
# [workspace.package] version set.
#
# Cargo.lock still has the old version afterwards, so build without --locked.
#
# Env:
#   VERSION   version to write, e.g. 1.2.3 (required)
#   MANIFEST  path to the crate's Cargo.toml (default: Cargo.toml)

set -euo pipefail

VERSION=${VERSION:-}
MANIFEST=${MANIFEST:-Cargo.toml}

if [ -z "$VERSION" ]; then
  echo "Error: no version given."
  exit 1
elif [[ ! "$VERSION" =~ ^[0-9A-Za-z.+-]+$ ]]; then
  echo "Error: invalid version: $VERSION"
  exit 1
elif [ ! -f "$MANIFEST" ]; then
  echo "Error: $MANIFEST not found."
  exit 1
fi

# version_kind <file> <section>: prints "value" if the section sets a version, "inherit" if it takes
# the workspace's, and nothing if it has no version or there's no such section.
version_kind() {
  awk -v section="$2" '
    /^[[:space:]]*\[/ {
      header = $0
      sub(/^[[:space:]]*/, "", header)
      sub(/[[:space:]]*(#.*)?$/, "", header)
      in_section = (header == section)
      next
    }
    !in_section { next }
    /^[[:space:]]*version[[:space:]]*=[[:space:]]*"/ { print "value"; exit }
    /^[[:space:]]*version[[:space:]]*\.[[:space:]]*workspace[[:space:]]*=[[:space:]]*true/ { print "inherit"; exit }
    /^[[:space:]]*version[[:space:]]*=[[:space:]]*\{.*workspace[[:space:]]*=[[:space:]]*true/ { print "inherit"; exit }
  ' "$1"
}

# set_version <file> <section>: replaces the quoted version in the section, keeping any comment.
set_version() {
  local tmpfile
  tmpfile=$(mktemp)
  awk -v section="$2" -v version="$VERSION" '
    /^[[:space:]]*\[/ {
      header = $0
      sub(/^[[:space:]]*/, "", header)
      sub(/[[:space:]]*(#.*)?$/, "", header)
      in_section = (header == section)
    }
    in_section && !set && /^[[:space:]]*version[[:space:]]*=[[:space:]]*"/ {
      sub(/"[^"]*"/, "\"" version "\"")
      set = 1
    }
    { print }
  ' "$1" > "$tmpfile"
  # cat instead of mv so the file keeps its permissions.
  cat "$tmpfile" > "$1"
  rm "$tmpfile"
}

# find_workspace <dir>: prints the nearest Cargo.toml from dir upwards with a [workspace] table.
find_workspace() {
  local dir
  dir=$(cd "$1" && pwd)
  while true; do
    if [ -f "$dir/Cargo.toml" ] && grep -q '^[[:space:]]*\[workspace\]' "$dir/Cargo.toml"; then
      echo "$dir/Cargo.toml"
      return
    elif [ "$dir" == "/" ]; then
      return
    fi
    dir=$(dirname "$dir")
  done
}

case "$(version_kind "$MANIFEST" '[package]')" in
  value)
    TARGET=$MANIFEST
    SECTION='[package]'
    ;;
  inherit)
    TARGET=$(find_workspace "$(dirname "$MANIFEST")")
    if [ -z "$TARGET" ]; then
      echo "Error: $MANIFEST inherits the workspace's version, but no Cargo.toml above it has a [workspace]."
      exit 1
    fi
    SECTION='[workspace.package]'
    ;;
  *)
    TARGET=$MANIFEST
    SECTION='[workspace.package]'
    ;;
esac

if [ "$(version_kind "$TARGET" "$SECTION")" != "value" ]; then
  echo "Error: no version in $SECTION of $TARGET to set."
  exit 1
fi

set_version "$TARGET" "$SECTION"
echo "Set the $SECTION version in $TARGET to $VERSION"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "path=$TARGET"
    echo "section=$SECTION"
  } >> "$GITHUB_OUTPUT"
fi
