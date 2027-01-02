#!/usr/bin/env bash
#
# Self-test for scripts/check-skill-version-bumped.sh and
# actions/skill-version/action.yml.
set -euo pipefail

# As a commit hook this inherits Git's repository variables, which `git -C`
# does not override, so the cases below would write to the caller's index.
# shellcheck disable=SC2046 # one variable name per word
unset $(git rev-parse --local-env-vars)

export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/check-skill-version-bumped.sh"
ACTION_YML="$REPO_ROOT/actions/skill-version/action.yml"
tmpdir="${TMPDIR:-/tmp}"
TMPDIR_ROOT="$(mktemp -d "${tmpdir%/}/check-skill-version.XXXXXXXXXX")"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

failures=0
last_output=""

init_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "Test"
}

write_skill() {
  local dir="$1"
  local name="$2"
  local version="$3"
  local body="${4:-Body text.}"
  mkdir -p "$dir/skills/$name"
  cat > "$dir/skills/$name/SKILL.md" <<EOF
---
name: $name
description: test skill
metadata:
  # comment inside metadata should not reset parser state
  version: $version
---

$body
EOF
}

expect_cmd() {
  local label="$1"
  local want="$2"
  local dir="$3"
  shift 3
  local got=0
  last_output="$(cd "$dir" && "$@" 2>&1)" || got=$?
  if [ "$got" -ne "$want" ]; then
    echo "FAIL [$label]: expected exit $want, got $got" >&2
    echo "  output: $last_output" >&2
    failures=$((failures + 1))
  fi
}

expect_exit() {
  local label="$1"
  local want="$2"
  local dir="$3"
  shift 3
  expect_cmd "$label" "$want" "$dir" "$SCRIPT" "$@"
}

# Extract the composite action's `run:` shell block so it is tested too.
ACTION_RUN="$TMPDIR_ROOT/action-run.sh"
awk '
  /^      run: \|$/ { inrun = 1; next }
  inrun {
    if ($0 ~ /^        / || $0 == "") {
      sub(/^        /, "")
      print
    } else {
      exit
    }
  }
' "$ACTION_YML" > "$ACTION_RUN"
chmod +x "$ACTION_RUN"
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -s bash "$SCRIPT" "$0" "$ACTION_RUN"
fi

expect_action_exit() {
  local label="$1"
  local want="$2"
  local dir="$3"
  shift 3
  expect_cmd "action: $label" "$want" "$dir" env GITHUB_ACTION_PATH="$REPO_ROOT/actions/skill-version" \
    DEFAULT_BRANCH=main REF_TYPE=branch "$@" bash "$ACTION_RUN"
}

# 1. Initial commit (unborn HEAD): valid skill passes, invalid --base exits 2,
#    malformed initial skill fails.
r="$TMPDIR_ROOT/initial"
init_repo "$r"
write_skill "$r" demo '0.1.0'
git -C "$r" add skills/demo/SKILL.md
expect_exit "initial commit malformed version fails" 1 "$r"
expect_exit "initial commit invalid --base exits 2" 2 "$r" --base nonexistent
write_skill "$r" demo '"0.1.0"'
git -C "$r" add skills/demo/SKILL.md
expect_exit "initial commit valid version passes" 0 "$r"

# 2. Clean tree (no changes under skills/) exits 0, including from subdir.
git -C "$r" commit -q -m "add skill"
expect_exit "clean tree" 0 "$r"
mkdir -p "$r/sub/dir"
expect_exit "clean tree from subdirectory" 0 "$r/sub/dir"

# 3. Unrelated file change exits 0.
echo "hi" > "$r/README.md"
git -C "$r" add README.md
expect_exit "unrelated file change" 0 "$r"
git -C "$r" commit -q -m "add readme"

# 4. Content edit without version bump fails (exit 1), even from subdirectory.
write_skill "$r" demo '"0.1.0"' "Updated body."
git -C "$r" add skills/demo/SKILL.md
expect_exit "content edit without bump" 1 "$r"
expect_exit "content edit without bump from subdirectory" 1 "$r/sub/dir"

# 5. Content edit with version bump passes (exit 0).
write_skill "$r" demo '"0.2.0"' "Updated body."
git -C "$r" add skills/demo/SKILL.md
expect_exit "content edit with bump" 0 "$r"
git -C "$r" commit -q -m "bump demo to 0.2.0"

# 6. Auxiliary file under skills/<name>/ without bump fails, with bump passes.
echo "extra" > "$r/skills/demo/extra.md"
git -C "$r" add skills/demo/extra.md
expect_exit "extra file without bump" 1 "$r"
write_skill "$r" demo '"0.3.0"' "Updated body."
git -C "$r" add skills/demo/SKILL.md
expect_exit "extra file with bump" 0 "$r"
git -C "$r" commit -q -m "add extra and bump to 0.3.0"

# 7. --base checks aggregate diff across commits.
base_sha="$(git -C "$r" rev-parse HEAD)"
write_skill "$r" demo '"0.3.0"' "No bump in commit."
git -C "$r" add skills/demo/SKILL.md
git -C "$r" commit -q -m "edit without bump"
expect_exit "base detects unbumped commit" 1 "$r" --base "$base_sha"
write_skill "$r" demo '"0.4.0"' "Bumped in follow-up commit."
git -C "$r" add skills/demo/SKILL.md
git -C "$r" commit -q -m "bump in follow-up"
expect_exit "base passes after follow-up bump" 0 "$r" --base "$base_sha"

# 8. Invalid --base or bad usage exits 2.
expect_exit "invalid base ref" 2 "$r" --base nonexistent-ref
expect_exit "bad flag" 2 "$r" --unknown

# 9. Missing or malformed metadata.version fails (bare, single-quoted, body ---).
write_skill "$r" bad-bare '0.1.0'
git -C "$r" add skills/bad-bare/SKILL.md
expect_exit "bare version fails" 1 "$r"
git -C "$r" reset -q HEAD -- skills/bad-bare
rm -rf "$r/skills/bad-bare"

write_skill "$r" bad-single "'0.1.0'"
git -C "$r" add skills/bad-single/SKILL.md
expect_exit "single-quoted version fails" 1 "$r"
git -C "$r" reset -q HEAD -- skills/bad-single
rm -rf "$r/skills/bad-single"

mkdir -p "$r/skills/no-frontmatter"
printf 'Title\n---\nmetadata:\n  version: "0.1.0"\n---\n' > "$r/skills/no-frontmatter/SKILL.md"
git -C "$r" add skills/no-frontmatter/SKILL.md
expect_exit "horizontal rules in body do not spoof frontmatter" 1 "$r"
git -C "$r" reset -q HEAD -- skills/no-frontmatter
rm -rf "$r/skills/no-frontmatter"

# 10. Skill directory without SKILL.md or partial deletion of SKILL.md fails;
#     deleting the entire skill directory exits 0.
mkdir -p "$r/skills/missing-skill-md"
echo "helper" > "$r/skills/missing-skill-md/helper.md"
git -C "$r" add skills/missing-skill-md/helper.md
expect_exit "skill dir missing SKILL.md fails" 1 "$r"
git -C "$r" reset -q HEAD -- skills/missing-skill-md
rm -rf "$r/skills/missing-skill-md"

git -C "$r" rm -q skills/demo/SKILL.md
expect_exit "deleting SKILL.md while extra.md remains fails" 1 "$r"
git -C "$r" reset -q HEAD -- skills/demo
git -C "$r" checkout -q -- skills/demo

git -C "$r" rm -q -r skills/demo
expect_exit "delete entire skill directory" 0 "$r"
git -C "$r" reset -q HEAD -- skills/demo
git -C "$r" checkout -q -- skills/demo

# 11. Renaming/moving a file out of skills/demo/ without bumping demo fails.
write_skill "$r" other '"0.1.0"' "Other skill."
git -C "$r" add skills/other/SKILL.md
git -C "$r" commit -q -m "add other skill"
git -C "$r" mv skills/demo/extra.md skills/other/extra.md
write_skill "$r" other '"0.2.0"' "Other skill bumped."
git -C "$r" add skills/other/SKILL.md
expect_exit "git mv out of demo without bumping demo fails" 1 "$r"
write_skill "$r" demo '"0.5.0"' "Demo bumped too."
git -C "$r" add skills/demo/SKILL.md
expect_exit "git mv passes once source skill bumped" 0 "$r"
git -C "$r" commit -q -m "move extra.md to other"

# 12. CRLF line endings are handled.
printf -- '---\r\nname: demo\r\ndescription: test\r\nmetadata:\r\n  version: "0.6.0"\r\n---\r\n\r\ncrlf\r\n' > "$r/skills/demo/SKILL.md"
git -C "$r" add skills/demo/SKILL.md
expect_exit "crlf version bump" 0 "$r"
git -C "$r" commit -q -m "bump demo to 0.6.0"

# 13. Large SKILL.md (>64 KB, exceeding OS pipe buffers) does not trip SIGPIPE.
large_body="$(awk 'BEGIN { for (i = 0; i < 2000; i++) print "0123456789012345678901234567890123456789" }')"
write_skill "$r" large '"0.1.0"' "$large_body"
git -C "$r" add skills/large/SKILL.md
expect_exit "large skill added" 0 "$r"
git -C "$r" commit -q -m "add large skill"
echo "extra line" >> "$r/skills/large/SKILL.md"
git -C "$r" add skills/large/SKILL.md
expect_exit "large skill edited without bump" 1 "$r"
write_skill "$r" large '"0.2.0"' "$large_body"
git -C "$r" add skills/large/SKILL.md
expect_exit "large skill edited with bump" 0 "$r"
git -C "$r" commit -q -m "bump large skill"

# 14. Skill directories / files with spaces, quotes, or backslashes do not
#     bypass the guard under C-quoting.
write_skill "$r" "my skill" '"0.1.0"' "Initial."
git -C "$r" add "skills/my skill/SKILL.md"
git -C "$r" commit -q -m "add spaced skill"
echo "quoted" > "$r/skills/my skill/foo\"bar.md"
git -C "$r" add "skills/my skill/foo\"bar.md"
expect_exit "quoted filename in spaced skill dir without bump fails" 1 "$r"
write_skill "$r" "my skill" '"0.2.0"' "Bumped."
git -C "$r" add "skills/my skill/SKILL.md"
expect_exit "quoted filename in spaced skill dir with bump passes" 0 "$r"
git -C "$r" commit -q -m "bump spaced skill"

# Like expect_action_exit with exit 1, for a guard whose exit code another
# guard shares: the output must also hold $want, which names the guard.
expect_action_error() {
  local label="$1"
  local want="$2"
  local dir="$3"
  shift 3
  expect_action_exit "$label" 1 "$dir" "$@"
  if [[ "$last_output" != *"$want"* ]]; then
    echo "FAIL [action: $label]: output does not name '$want'" >&2
    echo "  output: $last_output" >&2
    failures=$((failures + 1))
  fi
}

# 15. Composite action wrapper tests (no checkout, shallow checkout, PR, push,
#     merge queue).
no_git="$TMPDIR_ROOT/not-a-repo"
mkdir -p "$no_git"
expect_action_error "outside git checkout fails closed" "git checkout" "$no_git" \
  EVENT=push BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""

shallow="$TMPDIR_ROOT/shallow"
git clone -q --depth 1 "file://$r" "$shallow"
expect_action_exit "shallow checkout fails closed" 1 "$shallow" \
  EVENT=push BASE_REF="" BEFORE="0000000000000000000000000000000000000000" MERGE_GROUP_BASE=""

full_clone="$TMPDIR_ROOT/full"
git clone -q "file://$r" "$full_clone"
git -C "$full_clone" config user.email "test@example.com"
git -C "$full_clone" config user.name "Test"
expect_action_exit "pull_request missing base ref fails closed" 1 "$full_clone" \
  EVENT=pull_request BASE_REF=nonexistent BEFORE="" MERGE_GROUP_BASE=""
expect_action_exit "merge_group unreachable base fails closed" 1 "$full_clone" \
  EVENT=merge_group BASE_REF="" BEFORE="" MERGE_GROUP_BASE="0000000000000000000000000000000000000000"

prev_tip="$(git -C "$full_clone" rev-parse HEAD)"
# As actions/checkout leaves a pull request: a detached HEAD, and the base
# branch only as origin/main.
git -C "$full_clone" checkout -q --detach
git -C "$full_clone" branch -q -D main
write_skill "$full_clone" demo '"0.6.0"' "Unbumped PR edit."
git -C "$full_clone" add skills/demo/SKILL.md
git -C "$full_clone" commit -q -m "unbumped pr edit"
expect_action_exit "pull_request unbumped fails" 1 "$full_clone" \
  EVENT=pull_request BASE_REF=main BEFORE="" MERGE_GROUP_BASE=""
expect_action_exit "push unbumped fails" 1 "$full_clone" \
  EVENT=push BASE_REF="" BEFORE="$prev_tip" MERGE_GROUP_BASE=""
expect_action_exit "merge_group unbumped fails" 1 "$full_clone" \
  EVENT=merge_group BASE_REF="" BEFORE="" MERGE_GROUP_BASE="$prev_tip"

write_skill "$full_clone" demo '"0.7.0"' "Bumped PR edit."
git -C "$full_clone" add skills/demo/SKILL.md
git -C "$full_clone" commit -q -m "bumped pr edit"
expect_action_exit "pull_request bumped passes" 0 "$full_clone" \
  EVENT=pull_request BASE_REF=main BEFORE="" MERGE_GROUP_BASE=""
expect_action_exit "push bumped passes" 0 "$full_clone" \
  EVENT=push BASE_REF="" BEFORE="$prev_tip" MERGE_GROUP_BASE=""
expect_action_exit "merge_group bumped passes" 0 "$full_clone" \
  EVENT=merge_group BASE_REF="" BEFORE="" MERGE_GROUP_BASE="$prev_tip"

# No base in the event. HEAD is ahead of origin/main, as on a branch, so
# everything since the fork counts: the bump covers the edit after it.
write_skill "$full_clone" demo '"0.7.0"' "Unbumped edit after the bump."
git -C "$full_clone" add skills/demo/SKILL.md
git -C "$full_clone" commit -q -m "unbumped edit after the bump"
expect_action_exit "branch first push bumped before its last commit passes" 0 "$full_clone" \
  EVENT=push BASE_REF="" BEFORE="0000000000000000000000000000000000000000" MERGE_GROUP_BASE=""
expect_action_exit "branch workflow_dispatch bumped before its last commit passes" 0 "$full_clone" \
  EVENT=workflow_dispatch BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""

# The same commit as the tip of main. A manual run checks it alone. A scheduled
# run has no range, and a tag may gate a release, so neither checks anything.
git -C "$full_clone" update-ref refs/remotes/origin/main HEAD
expect_action_exit "main workflow_dispatch unbumped fails" 1 "$full_clone" \
  EVENT=workflow_dispatch BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""
expect_action_exit "main schedule exits 0" 0 "$full_clone" \
  EVENT=schedule BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""
expect_action_exit "tag push on main exits 0" 0 "$full_clone" \
  REF_TYPE=tag EVENT=push BASE_REF="" BEFORE="0000000000000000000000000000000000000000" MERGE_GROUP_BASE=""
expect_action_exit "tag workflow_dispatch on main exits 0" 0 "$full_clone" \
  REF_TYPE=tag EVENT=workflow_dispatch BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""

# A branch whose unbumped edit is not its last commit.
write_skill "$full_clone" demo '"0.7.0"' "Unbumped branch edit."
git -C "$full_clone" add skills/demo/SKILL.md
git -C "$full_clone" commit -q -m "unbumped branch edit"
git -C "$full_clone" commit -q --allow-empty -m "no skill change"
expect_action_exit "branch first push unbumped before its last commit fails" 1 "$full_clone" \
  EVENT=push BASE_REF="" BEFORE="0000000000000000000000000000000000000000" MERGE_GROUP_BASE=""
expect_action_exit "branch workflow_dispatch unbumped before its last commit fails" 1 "$full_clone" \
  EVENT=workflow_dispatch BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""
expect_action_exit "tag push off main exits 0" 0 "$full_clone" \
  REF_TYPE=tag EVENT=push BASE_REF="" BEFORE="0000000000000000000000000000000000000000" MERGE_GROUP_BASE=""

git -C "$full_clone" update-ref refs/remotes/origin/main HEAD
expect_action_exit "main workflow_dispatch with no skill change passes" 0 "$full_clone" \
  EVENT=workflow_dispatch BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""

# The default branch is not always main: this one is still at the fork.
git -C "$full_clone" update-ref refs/remotes/origin/trunk HEAD~2
expect_action_exit "default branch trunk, unbumped branch fails" 1 "$full_clone" \
  DEFAULT_BRANCH=trunk EVENT=push BASE_REF="" BEFORE="0000000000000000000000000000000000000000" MERGE_GROUP_BASE=""

# A manual run on an unbumped commit that main has since moved past.
git -C "$full_clone" checkout -q --detach HEAD~1
expect_action_exit "workflow_dispatch behind main unbumped fails" 1 "$full_clone" \
  EVENT=workflow_dispatch BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""

single="$TMPDIR_ROOT/single-commit"
init_repo "$single"
write_skill "$single" demo '"0.1.0"'
git -C "$single" add skills/demo/SKILL.md
git -C "$single" commit -q -m "initial"
expect_action_exit "workflow_dispatch on a root commit passes" 0 "$single" \
  EVENT=workflow_dispatch BASE_REF="" BEFORE="" MERGE_GROUP_BASE=""

if [ "$failures" -ne 0 ]; then
  echo "$failures test(s) failed." >&2
  exit 1
fi
echo "All check-skill-version-bumped.sh and actions/skill-version tests passed."
