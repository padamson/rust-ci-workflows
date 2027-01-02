# Changelog

All notable changes to this project are documented in this file. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- `skill-version-bumped` pre-commit hook: runs when a commit's only change
  under `skills/` is a symlink or a submodule. It used to skip that commit.
  Affects `pre-commit` pins only.

## [0.7.0] - 2027-01-02

### Added

- `actions/skill-characters` composite action and the `skill-characters`
  pre-commit hook: fail when a file under `skills/` holds a character outside
  a fixed set of visible ones (printable ASCII, and the punctuation, symbols,
  letters, and emoji that the README lists). A diff does not show characters
  such as zero-width ones and Unicode tags, and an agent reads them. Letters
  of other scripts, carriage returns, and the U+200D and U+FE0F in some emoji
  fail too, as do a file that is not UTF-8, a file name with a character
  outside the set, a symlink or submodule, and a file with an attribute that
  has Git change it on checkout or in an archive (`filter` and `eol=crlf`, for
  example). Affects both `github-actions` and `pre-commit` pins.

### Changed

- `actions/skill-version`: a manual run on the default branch now compares the
  last commit against `HEAD~1`. It does not see the other commits in the same
  push, so it can fail where the push passed, or miss an unbumped edit in an
  earlier commit. A branch's first push, force-push, or manual run
  compares against where the branch forked from the default branch. These used to
  pass without comparing, so they can now fail. Affects `github-actions` pins
  only.

## [0.6.0] - 2026-12-30

### Changed

- `mutation.yml`: the diff job builds mutants with incremental compilation,
  whatever a caller's `setup` sets `CARGO_INCREMENTAL` to. The full sweep
  stays non-incremental. A caller that builds through sccache needs
  `SCCACHE_ALLOW_INCREMENTAL=1` in `setup`.

## [0.5.0] - 2026-12-18

### Added

- `actions/sibling-reqs` composite action and the `sibling-reqs` pre-commit
  hook (`.pre-commit-hooks.yaml`, `scripts/check-sibling-reqs.sh`): fail when
  a publishable crate requires a workspace sibling at anything other than that
  sibling's full current version. Affects both `github-actions` and
  `pre-commit` pins.

## [0.4.0] - 2026-12-18

### Added

- `actions/skill-version` composite action and the `skill-version-bumped`
  pre-commit hook (`.pre-commit-hooks.yaml`,
  `scripts/check-skill-version-bumped.sh`): fail when content under
  `skills/<name>/` changes without bumping `metadata.version` in
  `skills/<name>/SKILL.md`. Affects both `github-actions` and `pre-commit`
  pins.

## [0.3.0] - 2026-12-17

### Added

- `supply-chain.yml`: a `locked` input for the advisory check, `root` (the
  default) or `all`. With `all`, every tracked `Cargo.lock` must match its
  manifests.

### Changed

- **Breaking:** `supply-chain.yml` fails on a tracked `Cargo.lock` below
  the root whose directory is not in `deny-manifests`. Such a tree had its
  advisories checked but not its bans, licenses, or sources.
- `supply-chain.yml`: the deny job runs the advisory check and the
  `deny-manifests` checks even when an earlier check failed, so one run
  reports every failure.
- `semver-preview.yml` asks the crates.io sparse index, not the API,
  whether a crate is published.

## [0.2.0] - 2026-11-19

### Added

- `supply-chain.yml`: a `deny-manifests` input, the directories outside the
  workspace whose bans, licenses, and sources the deny job also checks,
  unlocked, against the root's `deny.toml`. Each needs a tracked
  `Cargo.lock`, so the advisory check covers it too.
- `semver-preview.yml`: a `setup` input, Bash run before the build, as in
  `mutation.yml`.

### Changed

- **Breaking:** `mutation.yml`'s full-sweep jobs are renamed. The job is
  named `Mutation Testing (full)` and GitHub appends the shard, so a
  running sweep reports `Mutation Testing (full) (0)`, unsharded included,
  where it reported `Mutation Testing (full)` or `(full, shard 0/8)`. The
  old name had an expression in it, which showed up unevaluated on every
  push and pull request, where the sweep is skipped.

## [0.1.0] - 2026-11-16

### Added

- `supply-chain.yml`: cargo-deny's bans, licenses, and sources checks,
  cargo-lockpatrol's advisory check over every tracked `Cargo.lock`, and
  cargo-vet, which fails on a tag when `supply-chain/` is missing.
- `mutation.yml`: the per-diff mutation run on push and pull request, and
  the full sweep on manual and scheduled runs, with `shards`,
  `mutants-args`, and `setup` inputs.
- `semver-preview.yml`: `cargo semver-checks check-release` against the
  last crates.io release, on push and pull request.

[Unreleased]: https://github.com/padamson/rust-ci-workflows/compare/v0.7.0...HEAD
[0.7.0]: https://github.com/padamson/rust-ci-workflows/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/padamson/rust-ci-workflows/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/padamson/rust-ci-workflows/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/padamson/rust-ci-workflows/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/padamson/rust-ci-workflows/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/padamson/rust-ci-workflows/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/padamson/rust-ci-workflows/releases/tag/v0.1.0
