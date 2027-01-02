#!/usr/bin/env bash
#
# Self-test for scripts/check-skill-characters.sh and
# actions/skill-characters/action.yml.
set -euo pipefail

# As a commit hook this inherits Git's repository variables, which `git -C`
# does not override, so the cases below would write to the caller's index.
# shellcheck disable=SC2046 # one variable name per word
unset $(git rev-parse --local-env-vars)

export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/check-skill-characters.sh"
ACTION_YML="$REPO_ROOT/actions/skill-characters/action.yml"
tmpdir="${TMPDIR:-/tmp}"
TMPDIR_ROOT="$(mktemp -d "${tmpdir%/}/check-skill-characters.XXXXXXXXXX")"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

ADVICE="A skill may hold only tab, newline, printable ASCII, and a fixed set of other visible characters. Remove or replace the rest."
failures=0

# Each case gets a repo of its own, with one clean skill in it.
new_repo() {
  repo="$TMPDIR_ROOT/$1"
  mkdir -p "$repo/skills/demo"
  git -C "$repo" init -q -b main
  printf 'Plain text.\n' > "$repo/skills/demo/SKILL.md"
}

# The character at a hex codepoint, in UTF-8.
char() {
  perl -CO -e 'no warnings; print chr(hex(shift))' "$1"
}

# One line of text per hex codepoint, each with that character inside it.
lines_with() {
  perl -CO -e 'no warnings; print "a", chr(hex), "b\n" for @ARGV' "$@"
}

# Exit code and whole output (stdout and stderr together).
expect_cmd() {
  local label="$1" want_rc="$2" want_out="$3" dir="$4"
  shift 4
  local rc=0 out
  out="$(cd "$dir" && "$@" 2>&1)" || rc=$?
  if [ "$rc" -ne "$want_rc" ] || [ "$out" != "$want_out" ]; then
    {
      echo "FAIL [$label]: expected exit $want_rc, got $rc"
      echo "  expected output: $want_out"
      echo "  actual output:   $out"
    } >&2
    failures=$((failures + 1))
  fi
}

# Stage everything in the current repo, then check it.
expect() {
  local label="$1" want_rc="$2" want_out="$3"
  git -C "$repo" add -A
  expect_cmd "$label" "$want_rc" "$want_out" "$repo" "$SCRIPT"
}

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
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -s bash "$SCRIPT" "$0" "$ACTION_RUN"
fi

expect_action() {
  local label="$1" want_rc="$2" want_out="$3" dir="$4"
  expect_cmd "action: $label" "$want_rc" "$want_out" "$dir" \
    env GITHUB_ACTION_PATH="$REPO_ROOT/actions/skill-characters" bash "$ACTION_RUN"
}

new_repo clean
: > "$repo/skills/demo/empty.md"
expect "plain text and an empty file pass" 0 ""
expect_action "plain text and an empty file pass" 0 "" "$repo"

new_repo no-skills
rm -r "$repo/skills"
printf 'a%sb\n' "$(char 200B)" > "$repo/README.md"
expect "a repo with no skills passes, whatever its other files hold" 0 ""

# Both ends of every allowed range.
new_repo allowed
lines_with 9 20 7E A1 AC AE FF 393 394 398 39B 39E 3A0 3A3 3A6 3A8 3A9 \
  3B1 3B8 3BB 3BC 3BE 3C0 3C4 3C6 3C8 3C9 2010 2027 2030 205E 2070 2071 \
  2074 208E 2090 209C 2190 23FF 2500 27FF 1F300 1FAFF > "$repo/skills/demo/SKILL.md"
expect "both ends of every allowed range pass" 0 ""

# One line each, so a range that is too wide at either end drops a line from
# the output: the codepoint past each end of every allowed range, then
# invisible characters, then letters of other scripts.
new_repo outside
outside=(0 8 B C D 1F 7F 80 9F A0 AD 100
  391 392 395 397 399 39A 39C 39D 39F 3A1 3A2 3A4 3A5 3A7 3AA 3B0 3B9 3BA 3BD 3BF
  3C5 3C7 3CA 200F 2028 202F 205F 206F
  2072 2073 208F 209D 20FF 212A 2160 218F 2400 24FF 2800 1F2FF 1FB00
  200B 200C 200D 200E 2060 2065 FEFF 202A 202E 2066 2069 61C 34F 17B4 180B 180E
  FE00 FE0F FFA0 FFF9 115F 1160 3164 1BCA0 1D173 E0001 E007F E0080 E0100 E01EF
  E0FFF 430 3042 10FFFF)
lines_with "${outside[@]}" > "$repo/skills/demo/SKILL.md"
want=""
line=0
for cp in "${outside[@]}"; do
  line=$((line + 1))
  printf -v code 'U+%04X' "$((16#$cp))"
  want="${want}skills/demo/SKILL.md:$line: $code
"
done
expect "every other codepoint is named with its line" 1 "$want$ADVICE"
expect_action "every other codepoint is named with its line" 1 "$want$ADVICE" "$repo"

hidden="$(char 200B)"

new_repo repeats
printf 'a%sb%sc%sd\n%s\n' "$hidden" "$(char 2060)" "$hidden" "$hidden" > "$repo/skills/demo/SKILL.md"
expect "a line lists each of its codepoints once, in the order they appear" 1 "skills/demo/SKILL.md:1: U+200B U+2060
skills/demo/SKILL.md:2: U+200B
$ADVICE"

new_repo emoji
printf '%s%s%s %s%s\n' "$(char 1F469)" "$(char 200D)" "$(char 1F4BB)" "$(char 26A0)" "$(char FE0F)" \
  > "$repo/skills/demo/SKILL.md"
expect "an emoji's joiner and variation selector are not exempt" 1 "skills/demo/SKILL.md:1: U+200D U+FE0F
$ADVICE"

# Nothing in a skill's tree is left out: dotfiles, scripts, nested files, a
# file beside the skills, a name that needs quoting, a last line with no
# newline. Findings from every file are reported, not only the first.
new_repo whole-tree
mkdir -p "$repo/skills/demo/.hidden/deep"
printf '%s' "$hidden" > "$repo/skills/demo/.hidden/deep/notes"
printf '#!/bin/sh\n# %s\n' "$hidden" > "$repo/skills/demo/run me.sh"
printf '%s\n' "$hidden" > "$repo/skills/README.md"
expect "every tracked file under skills/ is read" 1 "skills/README.md:1: U+200B
skills/demo/.hidden/deep/notes:1: U+200B
skills/demo/run\\ me.sh:2: U+200B
$ADVICE"

# The index is what a commit takes, so that is what the hook has to read.
new_repo staged
printf '%s\n' "$hidden" > "$repo/skills/demo/SKILL.md"
git -C "$repo" add -A
printf 'Fixed, not staged.\n' > "$repo/skills/demo/SKILL.md"
expect_cmd "the staged content is read, not the working tree" 1 "skills/demo/SKILL.md:1: U+200B
$ADVICE" "$repo" "$SCRIPT"

new_repo untracked
git -C "$repo" add -A
printf '%s\n' "$hidden" > "$repo/skills/demo/draft.md"
expect_cmd "an untracked file is not read" 0 "" "$repo" "$SCRIPT"

new_repo subdirectory
printf '%s\n' "$hidden" > "$repo/skills/demo/SKILL.md"
git -C "$repo" add -A
mkdir "$repo/docs"
expect_cmd "a run from a subdirectory checks the whole repo" 1 "skills/demo/SKILL.md:1: U+200B
$ADVICE" "$repo/docs" "$SCRIPT"

# \211 is the first byte of a PNG. The lines around it are still read.
new_repo not-utf8
printf 'Text.\n\211PNG\n%s\n' "$hidden" > "$repo/skills/demo/logo.png"
expect "a line that is not UTF-8 fails, and the rest of the file is read" 1 "skills/demo/logo.png:2: not valid UTF-8
skills/demo/logo.png:3: U+200B
$ADVICE"

new_repo overlong
printf 'a\300\257b\n' > "$repo/skills/demo/SKILL.md"
expect "an overlong encoding is not read as the character it spells" 1 "skills/demo/SKILL.md:1: not valid UTF-8
$ADVICE"

new_repo utf-16
printf 'a\0b\0\n\0' > "$repo/skills/demo/SKILL.md"
expect "UTF-16 text fails on its NUL bytes" 1 "skills/demo/SKILL.md:1: U+0000
skills/demo/SKILL.md:2: U+0000
$ADVICE"

new_repo file-name
name="skills/demo/a${hidden}b$(char 2060).md"
printf 'Plain text.\n' > "$repo/$name"
printf -v qname '%q' "$name"
expect "hidden characters in a file name are found" 1 "$qname: U+200B U+2060 in the name
$ADVICE"

new_repo newline-in-name
name=$'skills/demo/a\nb.md'
printf 'Plain text.\n' > "$repo/$name"
printf -v qname '%q' "$name"
expect "a newline in a file name is not allowed" 1 "$qname: U+000A in the name
$ADVICE"

new_repo symlink
mkdir "$repo/docs"
printf '%s\n' "$hidden" > "$repo/docs/real.md"
ln -s ../../docs/real.md "$repo/skills/demo/linked.md"
expect "a symlink fails, since its target is not read" 1 \
  "skills/demo/linked.md: a symlink, which this check does not follow"

new_repo skills-symlink
mv "$repo/skills" "$repo/real"
ln -s real "$repo/skills"
expect "a skills directory that is a symlink fails" 1 \
  "skills: a symlink, which this check does not follow"

new_repo submodule
git -C "$repo" add -A
git -C "$repo" update-index --add \
  --cacheinfo "160000,1111111111111111111111111111111111111111,skills/vendored"
expect_cmd "a submodule fails, since its files are not read" 1 \
  "skills/vendored: a submodule, which this check does not follow" "$repo" "$SCRIPT"

# Git rewrites a file with either attribute on checkout, so what an agent
# reads is not what the index holds. `filter=lfs` is the common one.
new_repo filter
printf 'skills/** filter=fake\n' > "$repo/.gitattributes"
printf 'echo hi\n' > "$repo/skills/demo/run me.sh"
expect "a file with a filter attribute fails" 1 \
  "skills/demo/SKILL.md: the filter attribute, so what a reader gets can differ from this file
skills/demo/run\\ me.sh: the filter attribute, so what a reader gets can differ from this file"

new_repo encoding
printf 'skills/** working-tree-encoding=ISO-8859-1\n' > "$repo/.gitattributes"
expect "a file with a working-tree-encoding attribute fails" 1 \
  "skills/demo/SKILL.md: the working-tree-encoding attribute, so what a reader gets can differ from this file"

new_repo eol-crlf
printf 'skills/** text eol=crlf\n' > "$repo/.gitattributes"
expect "a file that Git checks out with carriage returns fails" 1 \
  "skills/demo/SKILL.md: the eol attribute, so what a reader gets can differ from this file"

new_repo eol-lf
printf '* text=auto eol=lf\n' > "$repo/.gitattributes"
expect "a file that Git checks out with newlines passes" 0 ""

# `git archive` expands the ASCII text here to U+200B.
new_repo export-subst
printf 'skills/** export-subst\n' > "$repo/.gitattributes"
# shellcheck disable=SC2016 # the variable is Git's
printf 'a$Format:%%xE2%%x80%%x8B$b\n' > "$repo/skills/demo/SKILL.md"
expect "a file that git archive rewrites fails" 1 \
  "skills/demo/SKILL.md: the export-subst attribute, so what a reader gets can differ from this file"

new_repo ident
printf 'skills/** ident\n' > "$repo/.gitattributes"
expect "a file with an ident attribute fails" 1 \
  "skills/demo/SKILL.md: the ident attribute, so what a reader gets can differ from this file"

# `git check-attr` prints the same word for these as for a filter that is off.
new_repo filter-named-unset
mkdir -p "$repo/docs"
printf '* filter=unset\n' > "$repo/.gitattributes"
printf '* filter=unspecified\n' > "$repo/skills/.gitattributes"
printf '* filter=unset\n' > "$repo/skills/demo/.gitattributes"
printf '* filter=unset\n' > "$repo/docs/.gitattributes"
expect "a filter named for an attribute state fails" 1 \
  ".gitattributes: a filter named unset or unspecified, which Git reports as no filter
skills/.gitattributes: a filter named unset or unspecified, which Git reports as no filter
skills/demo/.gitattributes: a filter named unset or unspecified, which Git reports as no filter"

new_repo staged-filter-name
printf '* filter=unset\n' > "$repo/.gitattributes"
git -C "$repo" add -A
: > "$repo/.gitattributes"
expect_cmd "a staged filter name is read, not the working tree's" 1 \
  ".gitattributes: a filter named unset or unspecified, which Git reports as no filter" "$repo" "$SCRIPT"

# On macOS and Windows this lands in the same directory as `skills/`.
new_repo case-variant
mv "$repo/skills" "$repo/moved"
mv "$repo/moved" "$repo/Skills"
printf '%s\n' "$hidden" > "$repo/Skills/demo/SKILL.md"
printf '* filter=unset\n' > "$repo/Skills/.gitattributes"
expect "a skills directory in another case is read" 1 \
  "Skills/demo/SKILL.md:1: U+200B
Skills/.gitattributes: a filter named unset or unspecified, which Git reports as no filter
$ADVICE"

new_repo filter-off
printf '* filter=fake\nskills/** -filter\n' > "$repo/.gitattributes"
expect "a filter that is turned off for skills passes" 0 ""

new_repo staged-attributes
printf 'skills/** filter=fake\n' > "$repo/.gitattributes"
git -C "$repo" add -A
: > "$repo/.gitattributes"
expect_cmd "the staged attributes are read, not the working tree's" 1 \
  "skills/demo/SKILL.md: the filter attribute, so what a reader gets can differ from this file" "$repo" "$SCRIPT"

# Perl's own switches must not change how the bytes are read.
new_repo perl-env
printf '%s\n' "$hidden" > "$repo/skills/demo/SKILL.md"
git -C "$repo" add -A
expect_cmd "PERL_UNICODE does not hide a character" 1 "skills/demo/SKILL.md:1: U+200B
$ADVICE" "$repo" env PERL_UNICODE=SD "$SCRIPT"

new_repo missing-object
git -C "$repo" update-index --add \
  --cacheinfo "100644,1111111111111111111111111111111111111111,skills/demo/gone.md"
expect_cmd "a file that cannot be read fails" 2 \
  "skill character check: cannot read skills/demo/gone.md from the index." "$repo" "$SCRIPT"

new_repo corrupt-index
printf 'not an index' > "$repo/.git/index"
rc=0
out="$(cd "$repo" && "$SCRIPT" 2>&1)" || rc=$?
case "$rc:$out" in
  2:*"skill character check: git ls-files failed.") ;;
  *)
    echo "FAIL [an unreadable index fails]: exit $rc, output: $out" >&2
    failures=$((failures + 1))
    ;;
esac

new_repo usage
expect_cmd "an argument is refused" 2 "usage: check-skill-characters.sh" "$repo" "$SCRIPT" skills/

outside_git="$TMPDIR_ROOT/outside-git"
mkdir "$outside_git"
not_git="skill character check: must run inside a git working tree."
expect_cmd "outside a git checkout fails" 2 "$not_git" "$outside_git" \
  env GIT_CEILING_DIRECTORIES="$TMPDIR_ROOT" "$SCRIPT"
GIT_CEILING_DIRECTORIES="$TMPDIR_ROOT" expect_action "outside a git checkout fails" 2 "$not_git" "$outside_git"

# A PATH with everything the script runs except perl.
bin="$TMPDIR_ROOT/bin"
mkdir "$bin"
for tool in bash git basename mktemp rm; do
  ln -s "$(command -v "$tool")" "$bin/$tool"
done
new_repo tools
git -C "$repo" add -A
expect_cmd "a missing perl fails" 2 "skill character check: needs perl on PATH." \
  "$repo" env PATH="$bin" "$SCRIPT"

# A tool that fails must not read as a file with no findings.
broken="$TMPDIR_ROOT/broken"
mkdir "$broken"
printf '#!/bin/sh\nexit 1\n' > "$broken/perl"
chmod +x "$broken/perl"
expect_cmd "a perl that fails is an error" 2 \
  "skill character check: perl failed on skills/demo/SKILL.md." \
  "$repo" env PATH="$broken:$PATH" "$SCRIPT"

for subcommand in check-attr grep; do
  stub="$TMPDIR_ROOT/no-$subcommand"
  mkdir "$stub"
  cat > "$stub/git" <<STUB
#!/bin/sh
[ "\$1" = $subcommand ] && exit 2
exec "$(command -v git)" "\$@"
STUB
  chmod +x "$stub/git"
  expect_cmd "a git $subcommand that fails is an error" 2 \
    "skill character check: git $subcommand failed." \
    "$repo" env PATH="$stub:$PATH" "$SCRIPT"
done

scratch="$TMPDIR_ROOT/scratch"
mkdir "$scratch"
expect_cmd "a run with its own TMPDIR passes" 0 "" "$repo" env TMPDIR="$scratch" "$SCRIPT"
if [ -n "$(ls -A "$scratch")" ]; then
  echo "FAIL [temporary files are removed]: left $(ls -A "$scratch")" >&2
  failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures test(s) failed." >&2
  exit 1
fi
echo "All check-skill-characters.sh and actions/skill-characters tests passed."
