# rust-ci-workflows

This repo holds reusable GitHub Actions workflows (`on: workflow_call`),
composite actions (`actions/`), and pre-commit hooks (`.pre-commit-hooks.yaml`)
that the Rust repos call from their `security.yml`, `test.yml`, `release.yml`,
and `.pre-commit-config.yaml`: `supply-chain.yml`, `mutation.yml`,
`semver-preview.yml`, `actions/skill-version`, and `actions/sibling-reqs`.
`README.md` says what each does and how to call it.

The crate at the root (`rust-ci-workflows-selftest`) is a fixture, not a
library. `ci.yml` calls the three workflows and both composite actions
against it through `./`, so a change runs end to end on the push before it is
tagged, and `mutation-sweep.yml` calls `mutation.yml` for the full sweep. Keep
its tests killing every mutant: the per-diff mutation run is part of this
repo's CI.

What the self-test does not prove:

- **The per-diff run's `cargo mutants` call** runs only when the push
  changes a `.rs` file. A push that changes only workflows ends at "no
  Rust source changed since <base>; nothing to mutate". To prove a change
  to `mutation.yml`'s diff job, make a small real edit to `src/lib.rs`
  (with its test) in the same push. An edit to the tests alone has no
  mutants, so the job passes without building anything.
  `mutation-sweep.yml` covers the full sweep, sharded in two, weekly and
  on a manual run. A manual run of `ci.yml` (to recover a push `[skip ci]`
  skipped) mutates nothing, so when the skipped push changed a `.rs` file,
  run `gh workflow run mutation-sweep.yml --ref main` as well.
- **The semver check itself.** The fixture is `publish = false`, so
  `semver-preview.yml` exercises only its crate listing; its crates.io
  index probe, its `setup` step, and the cargo-semver-checks install and
  run are first exercised by a caller with a published crate.
- **A failing deny job.** `fixtures/excluded` proves that
  `supply-chain.yml`'s `deny-manifests` step runs and passes, not that it
  fails on a bad license or source or on an unlisted `Cargo.lock`, nor that
  the later checks still run after an earlier one fails. The step's script
  can be run against a scratch repo to check the first two; the third waits
  for a caller's red run.

- **A failing skill version or sibling-reqs check in CI.** This repo has no
  `skills/` directory and its root fixture is a single `publish = false` crate,
  so `ci.yml`'s composite-action steps prove that `actions/skill-version` and
  `actions/sibling-reqs` resolve their scripts via `$GITHUB_ACTION_PATH` and
  run cleanly. `scripts/test-check-skill-version-bumped.sh` and
  `scripts/test-check-sibling-reqs.sh` cover the pass and fail cases in
  temporary repos.

## Development commands

    actionlint                              # lint workflows (and local action metadata via ci.yml)
    zizmor --offline .                      # security audit (CI runs it online)
    scripts/test-check-skill-version-bumped.sh
    scripts/test-check-sibling-reqs.sh
    prek validate-manifest .pre-commit-hooks.yaml
    cargo fmt --check
    cargo clippy --all-targets --locked -- -D warnings
    cargo fmt --check --manifest-path fixtures/excluded/Cargo.toml
    cargo clippy --manifest-path fixtures/excluded/Cargo.toml --all-targets --locked -- -D warnings
    cargo nextest run --workspace --locked
    cargo mutants                           # the fixture: every mutant caught
    cargo deny --workspace --locked check
    cargo vet

`prek install` once per clone puts actionlint, zizmor, the script
self-tests, and the fixture's fmt, clippy, and nextest checks behind the
commit hook.
The tools come from: actionlint, a release binary
(https://github.com/rhysd/actionlint/releases), checked against its
checksums file; zizmor, `cargo install --locked zizmor`; the cargo
subcommands, `cargo install` or `taiki-e/install-action` in CI.

## Gates

A change is ready when actionlint and zizmor are clean and the fixture's
fmt, clippy, nextest, and mutation runs pass. CI then proves the
workflows themselves: watch the push's `CI` run until every called job
is green before tagging. The push does not run the full mutation sweep, so
a change to `mutation.yml`'s sweep jobs also needs a green manual run of
`mutation-sweep.yml` on that commit.

## Changing a workflow

- Every action is pinned by commit SHA with the version in a comment, and
  every `taiki-e/install-action` step sets `fallback: none`.
- A job's `name:` is part of each caller's required check
  (`<caller job> / <name>`). Renaming one, removing or renaming an input,
  or making a gate stricter by default is a breaking change, which on 0.x
  is a minor bump.
- A repo-specific need becomes an input only when a local job beside the
  call cannot cover it.

## Releasing

1. Move the `## [Unreleased]` entries in `CHANGELOG.md` under a new
   version heading, and add the compare link.
2. Commit, push, and wait for `CI` on `main` to go green.
3. Tag that commit `vX.Y.Z` and push the tag. The `release tags` ruleset
   lets only an admin create, move, or delete a `v*` tag.

rust-project-template takes each release first; the other repos' Dependabot
moves their pins after its cooldown.

## Manual checks

What a session cannot check and the person reviewing the work can. A
hand-off before a commit names each one that applies, as its command and
what a pass looks like; CI is the backstop, not the plan.

**From a plain terminal** (the sandbox blocks these):

- The pre-commit hook, once per clone: `prek install --overwrite`. A pass
  is `.git/hooks/pre-commit` with `# File generated by prek` as its second
  line.
- A change to `.claude/settings.json`: the sandbox refuses writes to it,
  so apply the edit by hand, then run `/sandbox` in a new session. A pass
  is the resolved config showing the change. The file carries the
  standard per-repo block (`allowMachLookup` for `configd` and
  `trustd.agent`, and `excludedCommands` for `git *` and `gh *`); without
  it, `gh` cannot read its config and `cargo vet` panics in
  `system-configuration`.
- GitHub settings, which are admin changes. A session never runs these:

      gh api -X POST repos/padamson/rust-ci-workflows/rulesets --input .github/rulesets/release-tags.json
      gh api -X PUT repos/padamson/rust-ci-workflows/vulnerability-alerts
      gh api -X PUT repos/padamson/rust-ci-workflows/automated-security-fixes

  A pass is HTTP 201 for the ruleset (409 when it already exists) and 204
  for each `PUT`.
- Pushing a tag: the `release tags` ruleset reserves it for an admin.

**Not from a session at all**, changed on github.com: the `release tags`
ruleset once it exists, and Dependabot alerts and security updates under
the repo's code security settings.

**By eye:**

- Prose a caller will act on: the README's inputs and calling example, and
  the CHANGELOG entry.
- A workflow change: the first run of the changed job on GitHub, since
  nothing local runs it. A job that fires only on a schedule waits for it,
  or for a manual run where the workflow has one (`gh workflow run
  mutation-sweep.yml --ref <branch>` for the full sweep).
