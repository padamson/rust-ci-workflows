#!/usr/bin/env bash
#
# Fail when a shipped skill changes without a version bump.
#
# A skill reaches consumers through `npx skills add`, which copies it and
# has no version concept of its own. The frontmatter's `metadata.version`
# is the only version an installed copy carries, so a content change that
# leaves it alone is invisible to everyone who has the skill installed.
#
# The skill versions on its own cadence, not the crate's: the crate version
# on the default branch is the last release, while the skill there describes
# the next one, so pinning them together makes the skill claim a release
# whose binary it does not match.
#
# The rule: whenever content under `skills/<name>/` differs from a base
# revision, that skill's `metadata.version` must differ from it too. The
# pre-commit hook applies it per commit, index against HEAD. CI applies it
# with `--base <ref>` to everything since the merge base with that ref, the
# aggregate that actually lands, because the hook is per-clone and
# `--no-verify` skips it.
#
# One fixed-shape read: the version is the double-quoted string on the
# `version:` line under `metadata:`. A bare number or single quotes read as
# no version and fail.
#
# A ref that does not resolve or shares no history with HEAD is an error
# here. A caller that would rather skip in that case checks before calling.
set -euo pipefail

usage() {
  echo "usage: $(basename "$0") [--base <ref>]" >&2
  exit 2
}

base=HEAD
while [ $# -gt 0 ]; do
  case "$1" in
    --base)
      [ $# -ge 2 ] || usage
      base="$2"
      shift 2
      ;;
    *) usage ;;
  esac
done

toplevel=$(git rev-parse --show-toplevel 2>/dev/null) || {
  echo "skill version guard: must run inside a git working tree." >&2
  exit 2
}
cd "$toplevel"

# Everything below compares the index against `$base`. That serves both
# callers with one code path: the hook wants exactly the index, and a fresh
# CI checkout leaves the index equal to HEAD. On an unborn HEAD (initial
# commit), default `HEAD` compares against Git's empty tree so newly added
# skills still have their `metadata.version` shape checked.
if [ "$base" != HEAD ]; then
  base=$(git merge-base "$base" HEAD 2>/dev/null) || {
    echo "skill version guard: --base does not resolve or shares no history with HEAD." >&2
    exit 2
  }
elif ! git rev-parse -q --verify HEAD >/dev/null 2>&1; then
  base=$(git hash-object -t tree /dev/null)
fi

tmpdir="${TMPDIR:-/tmp}"
tmp_paths=$(mktemp "${tmpdir%/}/skill-version-paths.XXXXXXXXXX")
trap 'rm -f "$tmp_paths"' EXIT

# `--no-renames` so moving a file out of `skills/foo/` still reports
# `skills/foo/...` rather than only the destination path; `-z` so paths with
# quotes, backslashes, or control characters are never C-quoted.
rc=0
git diff --cached --no-renames -z --name-only "$base" -- skills/ > "$tmp_paths" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "skill version guard: git diff against $base failed (exit $rc)." >&2
  exit 2
fi
[ -s "$tmp_paths" ] || exit 0

# The one shape: inside the frontmatter (starting on line 1), under
# `metadata:`, an indented `version:` whose value is a non-empty double-quoted
# string. Anything else prints nothing, which reads as "no version", including
# a file that is absent at the revision, so the commit that first adds a skill
# compares against empty. CRLF is stripped first: a Windows checkout can hand
# back \r\n through the index while the guard reads bytes with `git show`.
# Drain stdin instead of calling `exit` early: under `pipefail`, closing the
# pipe before `git show` finishes triggers SIGPIPE (141) on files larger than
# the OS pipe buffer, which would fall into `|| old=""` / `|| new=""`.
read_skill_version() {
  tr -d '\r' | awk '
    done { next }
    NR == 1 {
      if ($0 != "---") done = 1
      next
    }
    /^---$/ { done = 1; next }
    /^[[:space:]]*(#|$)/ { next }
    /^metadata:[[:space:]]*(#.*)?$/ { inmeta = 1; next }
    inmeta && /^[^[:space:]]/ { inmeta = 0 }
    inmeta && /^[[:space:]]+version:[[:space:]]*"[^"][^"]*"[[:space:]]*(#.*)?$/ {
      s = $0
      sub(/^[[:space:]]+version:[[:space:]]*"/, "", s)
      sub(/".*$/, "", s)
      print s
      done = 1
    }
  '
}

extract_skill_dirs() {
  local path rest name
  while IFS= read -r -d '' path; do
    rest="${path#skills/}"
    case "$rest" in
      */*)
        name="${rest%%/*}"
        [ -n "$name" ] && printf 'skills/%s\0' "$name"
        ;;
    esac
  done < "$tmp_paths" | sort -zu
}

# One skill per directory under skills/; check each one whose content moved.
status=0
while IFS= read -r -d '' dir; do
  [ -n "$dir" ] || continue
  skill="$dir/SKILL.md"
  printf -v qdir '%q' "$dir"
  printf -v qskill '%q' "$skill"
  old=$(git show "$base:$skill" 2>/dev/null | read_skill_version) || old=""
  new=$(git show ":$skill" 2>/dev/null | read_skill_version) || new=""

  if [ -z "$new" ]; then
    # Skip only when no tracked files remain anywhere under `$dir/`.
    git ls-files --cached --error-unmatch -- ":(literal)$dir/" >/dev/null 2>&1 || continue
    if ! git cat-file -e ":$skill" 2>/dev/null; then
      echo "skill version guard: $qdir/ has tracked files but $qskill is missing." >&2
    else
      echo "skill version guard: $qskill has no readable metadata.version." >&2
      echo "Write it as a double-quoted string under metadata: it is the only" >&2
      echo "version an installed copy of the skill carries." >&2
    fi
    status=1
    continue
  fi
  if [ "$old" = "$new" ]; then
    echo "skill version guard: content under $qdir/ changed but $qskill still says $new." >&2
    echo "Bump metadata.version so installed consumers can see the update." >&2
    status=1
  fi
done < <(extract_skill_dirs)
exit "$status"
