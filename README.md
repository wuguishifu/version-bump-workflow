# version-bump-workflow

Reusable GitHub Actions for tag-based semver releases. The version lives only in git tags:
each release reads the latest `<prefix>X.Y.Z` tag on the remote, bumps it, and whatever
creates the release (`gh release create`, `softprops/action-gh-release`, ...) creates the
new tag.

| Action                                                    | What it does                                                               |
| --------------------------------------------------------- | -------------------------------------------------------------------------- |
| `wuguishifu/version-bump-workflow@v1`                     | Computes the next version from the latest tag                              |
| `wuguishifu/version-bump-workflow/plan-release@v1`        | Picks stable or prerelease, and the version, for a two-track release       |
| `wuguishifu/version-bump-workflow/release-notes@v1`       | Lists the pull requests merged since the last stable release               |
| `wuguishifu/version-bump-workflow/create-release@v1`      | Creates a stable release or prerelease, and optionally moves the `vN` tag  |
| `wuguishifu/version-bump-workflow/delete-artifacts@v1`    | Deletes a run's build artifacts once they've been released                 |
| `wuguishifu/version-bump-workflow/set-package-version@v1` | Writes a version into `package.json`, preserving its formatting            |
| `wuguishifu/version-bump-workflow/set-cargo-version@v1`   | Writes a version into `Cargo.toml`, or the workspace's when it's inherited |
| `wuguishifu/version-bump-workflow/docker-image@v1`        | Builds `<registry>/<image>:<version>-<sha>` and `:latest` refs             |

## Version bump

```yaml
- uses: actions/checkout@v4

- name: bump version
  id: version
  uses: wuguishifu/version-bump-workflow@v1
  with:
    bump-type: ${{ inputs.version-bump-type }}
```

The repo must be checked out first (tags are read with `git ls-remote origin`, so a
shallow checkout is fine). The job that creates the release needs `contents: write`.

| Input             | Default  | Description                                                                             |
| ----------------- | -------- | --------------------------------------------------------------------------------------- |
| `bump-type`       | `patch`  | `major`, `minor` or `patch`                                                             |
| `tag-prefix`      | `v`      | Prefix in front of `X.Y.Z`, e.g. `topaz-v` for per-app tags in a monorepo. May be empty |
| `initial-version` | `0.0.0`  | Version to bump from when no matching tag exists, so the first `major` is `1.0.0`       |
| `remote`          | `origin` | Git remote to read tags from                                                            |

| Output             | Example                              |
| ------------------ | ------------------------------------ |
| `version`          | `1.2.3`                              |
| `tag`              | `v1.2.3`                             |
| `previous-version` | `1.2.2` (empty if there was no tag)  |
| `previous-tag`     | `v1.2.2` (empty if there was no tag) |

Only tags that are exactly `<prefix>X.Y.Z` count: pre-release tags like `v2.0.0-beta` and
tags from other prefixes like `topaz-v1.0.0` (when the prefix is `v`) are ignored.

## Two-track releases

Every merge to `main` releases a patch version marked as a prerelease; running the workflow by
hand releases a stable version, bumped by the amount chosen, with notes listing the pull requests
merged since the last stable release. Both tracks share one tag sequence (`v1.2.3`, `v1.2.4`, ...);
only whether the GitHub release is a prerelease tells them apart.

```yaml
name: Release

on:
  push:
    branches: [main]
  workflow_dispatch:
    inputs:
      bump-type:
        description: How far to bump from the latest release
        required: true
        type: choice
        default: minor
        options: [major, minor, patch]

permissions:
  contents: read

# Manual runs share the group too: two runs computing versions at once would pick the same one.
concurrency:
  group: release
  cancel-in-progress: false

jobs:
  plan:
    # "skip-release" or "no-deploy" in the merge commit's message skips its prerelease.
    if: >-
      ${{ github.event_name == 'workflow_dispatch'
      || (!contains(github.event.head_commit.message, 'skip-release')
      && !contains(github.event.head_commit.message, 'no-deploy')) }}
    runs-on: ubuntu-latest
    outputs:
      version: ${{ steps.plan.outputs.version }}
      tag: ${{ steps.plan.outputs.tag }}
      stable: ${{ steps.plan.outputs.stable }}
    steps:
      - uses: actions/checkout@v4
      - id: plan
        uses: wuguishifu/version-bump-workflow/plan-release@v1
        with:
          bump-type: ${{ inputs.bump-type }}

  build:
    needs: plan
    # ... build with needs.plan.outputs.version, upload-artifact as build-*

  release:
    needs: [plan, build]
    runs-on: ubuntu-latest
    permissions:
      contents: write # creating the release creates its tag
      pull-requests: read # the notes list merged pull requests
    steps:
      - uses: actions/checkout@v4
      - uses: actions/download-artifact@v4
        with:
          pattern: build-*
          path: out
          merge-multiple: true

      - id: notes
        uses: wuguishifu/version-bump-workflow/release-notes@v1
        with:
          stable: ${{ needs.plan.outputs.stable }}

      # Creating the release creates the tag the next version counts from, so it's the last step
      # that can fail: a re-run of anything before it computes the same version.
      - uses: wuguishifu/version-bump-workflow/create-release@v1
        with:
          tag: ${{ needs.plan.outputs.tag }}
          stable: ${{ needs.plan.outputs.stable }}
          files: out/*
          notes-file: ${{ steps.notes.outputs.path }}

  # Only after everything succeeded, so "Re-run failed jobs" still has the builds otherwise.
  cleanup:
    needs: release
    runs-on: ubuntu-latest
    permissions:
      actions: write
    steps:
      - uses: wuguishifu/version-bump-workflow/delete-artifacts@v1
        with:
          prefix: build-
```

In a monorepo, give each app its own `tag-prefix` (`clipper-v`), pass a `label` to
release-notes so each app's notes only list its own pull requests, and set `latest: false` on
create-release, since "latest" means nothing across apps.

## Plan release

```yaml
- uses: actions/checkout@v4

- id: plan
  uses: wuguishifu/version-bump-workflow/plan-release@v1
  with:
    bump-type: ${{ inputs.bump-type }}
```

A stable release bumps by `bump-type` and fails unless it runs on `stable-branch`. A prerelease
always bumps the patch, so `bump-type` is ignored and may be empty, as `inputs.bump-type` is on a
push.

| Input             | Default                                           | Description                                                |
| ----------------- | ------------------------------------------------- | ---------------------------------------------------------- |
| `bump-type`       | `minor`                                           | `major`, `minor` or `patch`, for a stable release          |
| `stable`          | `${{ github.event_name == 'workflow_dispatch' }}` | `true` for a stable release, `false` for a prerelease      |
| `stable-branch`   | `main`                                            | Branch stable releases must be made from. Empty allows any |
| `tag-prefix`      | `v`                                               | As for the version bump                                    |
| `initial-version` | `0.0.0`                                           | As for the version bump                                    |
| `remote`          | `origin`                                          | As for the version bump                                    |

Outputs the version bump's `version`, `tag`, `previous-version` and `previous-tag` (the latest
tag, prerelease or not), plus `stable` and `prerelease` (`'true'` or `'false'`) and the
`bump-type` applied.

## Release notes

```yaml
- id: notes
  uses: wuguishifu/version-bump-workflow/release-notes@v1
  with:
    stable: ${{ needs.plan.outputs.stable }}
    footer: "Image: `${{ steps.image.outputs.image }}`"
```

A stable release's notes list the pull requests merged since the last stable release (or every one,
for the first), followed by the footer and the commit:

```md
## Changes since v1.2.0

- feat: add albums (#12)
- fix: rotate HEIC photos (#14)

Image: `ghcr.io/owner/app:1.3.0`

Built from 3f2a….
```

A prerelease's notes are just the footer and the commit. The last stable release is the latest
GitHub release that isn't a draft or prerelease with an exact `<tag-prefix>X.Y.Z` tag. A pull
request counts when the commit it merged as is between that release and this one, so squash,
merge and rebase merges all work.

The repo must be checked out first; a shallow checkout is fine, since the history is fetched when
it's needed. The job needs `pull-requests: read`.

| Input         | Default                                           | Description                                           |
| ------------- | ------------------------------------------------- | ----------------------------------------------------- |
| `stable`      | `${{ github.event_name == 'workflow_dispatch' }}` | `true` for a stable release, `false` for a prerelease |
| `tag-prefix`  | `v`                                               | Prefix of the releases' tags. May be empty            |
| `label`       | (none)                                            | Only list pull requests with this label               |
| `base-branch` | `main`                                            | Branch the pull requests were merged into             |
| `footer`      | (none)                                            | Markdown to add after the list                        |
| `sha`         | `${{ github.sha }}`                               | Commit being released                                 |
| `path`        | `$RUNNER_TEMP/release-notes.md`                   | File to write                                         |

Outputs `path`, and `previous-tag` and `previous-version` for the last stable release (empty for a
prerelease or the first stable release).

## Create release

```yaml
- uses: wuguishifu/version-bump-workflow/create-release@v1
  with:
    tag: ${{ needs.plan.outputs.tag }}
    stable: ${{ needs.plan.outputs.stable }}
    files: |
      out/*.tar.gz
      out/*.sha256
    notes-file: ${{ steps.notes.outputs.path }}
```

A stable release is marked latest; a prerelease is marked as one and never latest. Without a
`notes-file`, GitHub generates the notes, starting from the last stable release for a stable
release rather than from the prerelease before it. The job needs `contents: write`.

| Input            | Default                                           | Description                                                                               |
| ---------------- | ------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| `tag`            | (required)                                        | Tag to create                                                                             |
| `stable`         | `${{ github.event_name == 'workflow_dispatch' }}` | `true` for a stable release, `false` for a prerelease                                     |
| `files`          | (none)                                            | Files to attach, one glob per line. Each has to match a file; directories are skipped     |
| `notes-file`     | (none)                                            | Notes to use. Empty generates them                                                        |
| `latest`         | `auto`                                            | `auto` marks stable releases latest. `false` for monorepos where several apps release     |
| `title`          | the tag                                           | Release title                                                                             |
| `target`         | `${{ github.sha }}`                               | Commit to tag                                                                             |
| `tag-prefix`     | `v`                                               | Prefix in front of `X.Y.Z` in the tag                                                     |
| `move-major-tag` | `false`                                           | Point `<tag-prefix>N` at the target after a stable release, for actions. Needs a checkout |

Outputs `url`, and `major-tag` (`v1`) when it moved one.

## Delete artifacts

```yaml
cleanup:
  needs: release
  runs-on: ubuntu-latest
  permissions:
    actions: write
  steps:
    - uses: wuguishifu/version-bump-workflow/delete-artifacts@v1
      with:
        prefix: |
          tauri-app-
          tauri-update-signatures-
```

Deletes this run's artifacts whose names start with one of the prefixes, or all of them with no
`prefix`. Run it after the release, so a failed run keeps its builds for "Re-run failed jobs".
Outputs how many it `deleted`.

## Set package version

```yaml
- uses: wuguishifu/version-bump-workflow/set-package-version@v1
  with:
    version: ${{ needs.version.outputs.version }}
    path: package.json # default
```

Fails if the file has no top-level `"version"` field.

## Set Cargo version

```yaml
- uses: wuguishifu/version-bump-workflow/set-cargo-version@v1
  with:
    version: ${{ needs.plan.outputs.version }}
    path: apps/desktop/src-tauri/Cargo.toml # default: Cargo.toml
```

Sets the crate's `[package]` version. When the crate inherits the workspace's version
(`version.workspace = true`), it sets `[workspace.package]` in the nearest `Cargo.toml` above it
with a `[workspace]` instead; a virtual workspace's own manifest works too. Comments and the rest
of the file are kept. `Cargo.lock` still has the old version, so build without `--locked`. Outputs
the `path` and `section` it changed.

## Docker image

```yaml
- name: docker image
  id: docker
  uses: wuguishifu/version-bump-workflow/docker-image@v1
  with:
    version: ${{ steps.version.outputs.tag }}
    image: wuguishifu/universe/topaz
    registry: ghcr.io # default

- run: |
    docker build -t ${{ steps.docker.outputs.image }} -t ${{ steps.docker.outputs.image-latest }} .
    docker push ${{ steps.docker.outputs.image }}
    docker push ${{ steps.docker.outputs.image-latest }}
```

Outputs `tag` (`topaz-v1.2.3-abcd1234`), `image` (`ghcr.io/wuguishifu/universe/topaz:topaz-v1.2.3-abcd1234`),
`image-latest` (`ghcr.io/wuguishifu/universe/topaz:latest`) and `image-name`
(`ghcr.io/wuguishifu/universe/topaz`). The image name is lowercased, since registries
reject uppercase and `github.repository` can contain it.

## Examples

### Single-package app with binaries (homework-downloader, gtools)

```yaml
jobs:
  version:
    runs-on: ubuntu-latest
    outputs:
      version: ${{ steps.version.outputs.version }}
      tag: ${{ steps.version.outputs.tag }}
    steps:
      - uses: actions/checkout@v4
      - id: version
        uses: wuguishifu/version-bump-workflow@v1
        with:
          bump-type: ${{ inputs.version-bump-type }}

  build:
    needs: version
    steps:
      - uses: actions/checkout@v4
      - uses: wuguishifu/version-bump-workflow/set-package-version@v1
        with:
          version: ${{ needs.version.outputs.version }}
      # ... build

  release:
    needs: [version, build]
    permissions:
      contents: write
    steps:
      - uses: softprops/action-gh-release@v2
        with:
          tag_name: ${{ needs.version.outputs.tag }}
```

### Monorepo with per-app tags (universe)

```yaml
- id: version
  uses: wuguishifu/version-bump-workflow@v1
  with:
    bump-type: ${{ inputs.version-bump-type }}
    tag-prefix: ${{ inputs.app }}-v

- id: docker
  uses: wuguishifu/version-bump-workflow/docker-image@v1
  with:
    version: ${{ steps.version.outputs.tag }}
    image: ${{ steps.config.outputs.registry_path }}

# ... build and push

- run: gh release create "${{ steps.version.outputs.tag }}" --target "$GITHUB_SHA" --latest=false
```

## Development

```sh
./test/test.sh
```

runs the scripts against a throwaway local remote. CI also runs the actions themselves.

### Releasing

Releases use this repo's own actions, from the commit being released.

- Every merge to `main` that changes an action releases the next patch as a prerelease. Consumers
  can pin it (`@v1.2.3`) to try it; `@v1` doesn't move.
- Running the **Release** workflow by hand (Actions → Release → Run workflow, or
  `gh workflow run release.yml -f bump-type=minor`) releases a stable version and moves `vN` to it.

Both run the tests first. Breaking changes to inputs or outputs need a `major` bump, so consumers
on the old `vN` aren't broken.
