# rust-ci-workflows

Reusable GitHub Actions workflows, composite actions, and pre-commit hooks for
the gates my Rust repos share: cargo-deny and cargo-vet, mutation testing, a
semver preview, a skill version guard, a check that skills hold only visible
characters, and a workspace sibling-requirements check. Each repo calls the
workflows and actions and pins the hooks here instead of carrying copies, so a
fix to a gate is one release here and a Dependabot bump in each repo.

Repo-specific config and crate-level local hooks stay in each repo:
`deny.toml`, `supply-chain/`, `.cargo/mutants.toml`, `.config/nextest.toml`,
and the local `cargo` hooks. The workflows read those config files from the
caller's checkout.

## The workflows

| Workflow | Jobs (check names) | Runs on the caller's |
|---|---|---|
| `supply-chain.yml` | `License & Dependency Check`, `Supply Chain Review` | every event |
| `mutation.yml` | `Mutation Testing (diff)`; `Mutation Testing (full) (<shard>)` | diff: `push`, `pull_request`; full: `workflow_dispatch`, `schedule` |
| `semver-preview.yml` | `Semver preview` | `push`, `pull_request` |

A called job reports its check as `<caller job> / <job name>`, so a caller
job named `supply-chain` produces `supply-chain / Supply Chain Review`.
Branch rulesets and any script that lists required checks need the `/`
form. GitHub appends the shard to each full-sweep job's name, so they run
as `Mutation Testing (full) (0)` through `(7)` with `shards: 8`, counting
from zero as cargo-mutants does (and as `(full) (0)` alone with the
default `shards: 1`), and are listed as `Mutation Testing (full)` on the
runs that skip them. None of them suits a required check,
since they run only on manual and scheduled runs.

`supply-chain.yml` runs `cargo deny check bans licenses sources` with
`--locked`, then the advisory check over every tracked `Cargo.lock` through
[cargo-lockpatrol](https://github.com/padamson/cargo-lockpatrol), then `cargo
vet` (a release binary from install-action, so Dependabot moves its version
with the action's pin). A repo with no `supply-chain/audits.toml` skips vet, except on a tag,
where it fails: with no store, nothing vets what the release publishes.
Release workflows call it on the tag for that reason. The deny job runs its
three checks whatever the earlier ones found, so one red run shows a
license failure and an advisory together. Its inputs:

| Input | Type | Default | What it does |
|---|---|---|---|
| `deny-manifests` | string | `""` | Directories outside the workspace, one per line, each with its own `Cargo.toml` and a tracked `Cargo.lock` (a fuzz tree, say). The deny job runs `cargo deny --workspace check bans licenses sources` on each with the root's `deny.toml`. It fails on a directory without a tracked lockfile, since the advisory check would have skipped it, and on a tracked `Cargo.lock` below the root whose directory is not listed, since its bans, licenses, and sources would go unchecked. |
| `locked` | string | `root` | Which lockfiles the advisory check requires to match their manifests: `root` (the root `Cargo.lock`) or `all` (every tracked one). Passed to cargo-lockpatrol. |

The `deny-manifests` runs are not `--locked`. An excluded tree's lockfile
goes stale whenever a dependency it shares with the workspace moves, and a
locked run would fail on that routine drift; a pre-commit hook is the place
to catch it. They run after the advisory check, which reads the committed
lockfiles. A repo whose hook or CI already fails a stale excluded lockfile
(a `--locked` build of each tree, say) can pass `locked: all`, and the
advisory check then fails a stale one too, rather than checking a
re-resolved graph.

`mutation.yml` runs `cargo mutants --in-diff` over the lines a push or pull
request changed, and the full sweep on a manual or scheduled run. A
branch's first push, and a force-push whose previous tip is gone, are
diffed against the default branch, so every commit the branch adds is
covered. Call it once per workflow run: the report artifacts have fixed
names (`mutation-report-diff`, `mutation-report`), and a second call in the
same run fails at its upload. It fails on exit 3 (a mutant timed out). A mutant known to hang goes in the caller's
`exclude_re` with a comment saying the timeout detects it, so a new timeout
still shows up red. Its inputs:

| Input | Type | Default | What it does |
|---|---|---|---|
| `shards` | number | `1` | Splits the full sweep into that many jobs, round-robin. |
| `mutants-args` | string | `""` | Extra arguments for every `cargo mutants` call, parsed as shell words, so quote one that contains spaces. |
| `setup` | string | `""` | Bash run before the build in both jobs, *e.g.* stubbing wasm-pack output. Append to `$GITHUB_ENV` to set a variable for later steps, except `CARGO_INCREMENTAL`, which each job sets itself. |

The diff job builds with `CARGO_INCREMENTAL=1`, since each mutant is a small
change to one crate. The full sweep builds with `CARGO_INCREMENTAL=0`, as a
check on the diff job: a compiler bug that reuses stale code could report a
mutant as caught without testing it. A caller that builds through sccache
appends `SCCACHE_ALLOW_INCREMENTAL=1` to `$GITHUB_ENV` in `setup`, since
sccache otherwise exits with an error when `CARGO_INCREMENTAL=1` is set.

Both jobs leave `copy_target` at cargo-mutants's default (`false`), so
`Swatinem/rust-cache` caches only the registry and git sources rather than
`target/`. Caching `target/` does not pay: copying it into a fresh temporary
build directory still invalidates Cargo's path-dependent fingerprints, so the
larger cache restore (roughly 1.6 GB vs 67 MB on a workspace the size of
`playwright-rust`) costs more time than it saves on the baseline build.

`semver-preview.yml` runs `cargo semver-checks check-release` on each
publishable crate that has a library target and is already on crates.io.
It is the early signal for a release's semver gate, not a required check:
between releases `Cargo.toml` still carries the last released version, so
a red run means the next release needs a bigger bump than planned. Its
input:

| Input | Type | Default | What it does |
|---|---|---|---|
| `setup` | string | `""` | Bash run before the build, as in `mutation.yml`. The crates.io baseline runs the same build scripts as the current tree, so a variable that tells a build script to skip a download goes here, appended to `$GITHUB_ENV`. |

## Calling them

Pin each call by commit SHA with the version in a comment, so Dependabot's
`github-actions` entry can move the pin:

```yaml
permissions:
  contents: read

jobs:
  supply-chain:
    uses: padamson/rust-ci-workflows/.github/workflows/supply-chain.yml@<sha> # v0.7.0
    with:
      deny-manifests: |
        fuzz
        crates/site

  semver-preview:
    uses: padamson/rust-ci-workflows/.github/workflows/semver-preview.yml@<sha> # v0.7.0
    with:
      setup: echo "PLAYWRIGHT_SKIP_DRIVER_DOWNLOAD=1" >> "$GITHUB_ENV"

  mutation:
    uses: padamson/rust-ci-workflows/.github/workflows/mutation.yml@<sha> # v0.7.0
    with:
      shards: 8
      mutants-args: --test-workspace=true
      setup: |
        mkdir -p crates/viz/pkg
        touch crates/viz/pkg/viz.js crates/viz/pkg/viz_bg.wasm
        echo "PLAYWRIGHT_SKIP_DRIVER_DOWNLOAD=1" >> "$GITHUB_ENV"
```

A called workflow gets no more permission than its caller gives it, and
all three need only `contents: read`. A repo that publishes no crates
leaves out `semver-preview`. A repo that runs a weekly schedule for its
other jobs but wants the full mutation sweep on manual runs only puts `if:
github.event_name != 'schedule'` on its `mutation` job. A job only one repo
needs (a fuzz smoke test, say) stays a local job beside the calls.

## Composite actions

Single-script checks ship as composite actions under `actions/`, so they run
against the caller's checkout through `$GITHUB_ACTION_PATH` (one checkout,
no `<caller job> / <called job>` check-name prefix, and usable as steps inside
existing jobs):

| Action | Script | Requires |
|---|---|---|
| `actions/skill-version` | `scripts/check-skill-version-bumped.sh` | `actions/checkout` with `fetch-depth: 0` |
| `actions/skill-characters` | `scripts/check-skill-characters.sh` | `actions/checkout`, and `perl` on `PATH` |
| `actions/sibling-reqs` | `scripts/check-sibling-reqs.sh` | `actions/checkout`, `cargo`, and `jq` on `PATH` |

`actions/skill-version` fails when any file under `skills/<name>/` changes
without bumping `metadata.version` (a double-quoted string under `metadata:` in
`skills/<name>/SKILL.md`) relative to the PR base branch or the previous push
tip. With no reachable base, it compares a branch with where it forked from the
default branch. A tag, and any run on the default branch other than a push or a
manual run, exits 0 with a notice, as does a force-push there. It rejects a
shallow checkout up front so a caller missing `fetch-depth: 0` cannot pass
silently.

A manual run on the default branch is compared with `HEAD~1`, because the event
does not say where the push began. It checks the last commit only, so its result
can differ from the push's. It fails when the last commit edits a skill that an
earlier commit in the same push bumped, and it passes when the unbumped edit is
in an earlier commit. After a push of several commits that skipped CI, check the
earlier ones by hand.

The action takes no inputs:

```yaml
  skill-version:
    name: Skill version guard
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - uses: actions/checkout@<sha> # v7
        with:
          fetch-depth: 0
          persist-credentials: false
      - uses: padamson/rust-ci-workflows/actions/skill-version@<sha> # v0.7.0
```

`actions/skill-characters` fails when a tracked file under `skills/`
holds a character outside a fixed set of visible ones. An agent reads every
character of a skill, and a diff does not show some of them (zero-width
characters, bidirectional controls, Unicode tags, variation selectors), so
instructions hidden in them get past a review. No list of characters to block
stays complete, so the check allows these and fails on the rest:

| Allowed | Code points |
|---|---|
| Tab, newline, and printable ASCII | U+0009, U+000A, U+0020 to U+007E |
| Latin-1 letters and signs | U+00A1 to U+00AC, U+00AE to U+00FF |
| Greek letters that do not pass for Latin ones | `ΓΔΘΛΞΠΣΦΨΩ`, `αβγδεζηθλμξπρςστφψω` |
| Punctuation (dashes, curly quotes, the ellipsis, bullets) | U+2010 to U+2027, U+2030 to U+205E |
| Superscripts and subscripts | U+2070, U+2071, U+2074 to U+208E, U+2090 to U+209C |
| Arrows, mathematical operators, and technical symbols | U+2190 to U+23FF |
| Box drawing, shapes, symbols, and dingbats | U+2500 to U+27FF |
| Emoji and pictographs | U+1F300 to U+1FAFF |

Each finding names the file, the line, and the code points. The set starts
narrow, because widening it later breaks no caller. Some of what fails is
visible, or easy to commit without noticing:

- A letter of another script, such as Cyrillic, and a Greek letter that passes
  for a Latin one, such as omicron.
- A carriage return, so skill files are committed with LF line endings.
- The U+200D and U+FE0F that some emoji carry, since an exemption would be a
  place to hide text. An emoji that loses its U+FE0F is still readable. One
  joined with U+200D has to be replaced.
- A file that is not UTF-8, which includes an image.
- A file name that holds a character outside the set.
- A symlink or a submodule, since the check does not follow it.
- A file with an attribute that has Git change it on checkout or in an archive:
  `filter` (Git LFS, say), `working-tree-encoding`, `ident`, `export-subst`, or
  `eol=crlf`.

It is not a full check for look-alikes. Some symbols in the set still pass for
ASCII ones, such as U+2212 for a hyphen and U+2215 for a slash, so read a
command or a URL in a skill with that in mind.

The check reads the index and the whole tree, so it needs no history. It reads
`Skills/`, or any other case, as well. It takes no inputs and fits as a step
inside an existing job:

```yaml
      - uses: padamson/rust-ci-workflows/actions/skill-characters@<sha> # v0.7.0
```

`actions/sibling-reqs` fails when a publishable crate requires a workspace
sibling at anything other than that sibling's full current version (`0.4.1`,
`^0.4.1`, or `=0.4.1`, ignoring build metadata and `dev-dependencies`). It is a
no-op in a single-crate repo, takes no inputs, and fits as a step inside an
existing job such as `Lint` or `Release references` (set `persist-credentials:
false` on the job's checkout, since a composite step shares the job's token):

```yaml
      - uses: padamson/rust-ci-workflows/actions/sibling-reqs@<sha> # v0.7.0
```

## Pre-commit hooks

[`.pre-commit-hooks.yaml`](.pre-commit-hooks.yaml) exposes the script-based
gates for `prek` / `pre-commit`:

| Hook id | Script | Runs on |
|---|---|---|
| `skill-version-bumped` | `scripts/check-skill-version-bumped.sh` | `^skills/` |
| `skill-characters` | `scripts/check-skill-characters.sh` | `(?i)^(skills(/\|$)\|\.gitattributes$)` |
| `sibling-reqs` | `scripts/check-sibling-reqs.sh` | `(^|/)Cargo\.toml$` |

Pin the repo by commit SHA with the version in a comment so Dependabot's
`pre-commit` entry moves the pin:

```yaml
repos:
  - repo: https://github.com/padamson/rust-ci-workflows
    rev: <sha> # frozen: v0.7.0
    hooks:
      - id: skill-version-bumped
      - id: skill-characters
      - id: sibling-reqs
```

## Versions

Releases are tagged `vX.Y.Z`, and the history is in
[`CHANGELOG.md`](CHANGELOG.md). Renaming a job (and so a required check),
removing or renaming an input, or making a gate stricter by default is a
breaking change. While the version is 0.x that means a minor bump. Because
Dependabot tracks `github-actions` workflow pins and `pre-commit` hook pins
separately, release notes say which ecosystem a change affects.

A release reaches every calling repo within one Dependabot cycle, so
rust-project-template takes each release first, and the callers' Dependabot
cooldown is the window to catch a bad one.

## License

Licensed under either of [Apache License, Version 2.0](LICENSE-APACHE) or
[MIT license](LICENSE-MIT) at your option.
