#!/usr/bin/env bash
#
# Fail when a shipped skill holds a character outside an allowed set.
#
# An agent reads every character of a skill, and a diff does not show some of
# them (zero-width characters, bidirectional controls, Unicode tags, variation
# selectors), so instructions hidden in them get past a review. No list of
# characters to block stays complete, so the check allows a fixed set of
# visible ones and fails on the rest:
#
#   - tab, newline, and printable ASCII (U+0020 to U+007E)
#   - Latin-1 letters and signs: U+00A1 to U+00AC, U+00AE to U+00FF
#   - Greek letters that do not pass for Latin ones
#   - punctuation: U+2010 to U+2027, U+2030 to U+205E
#   - superscripts and subscripts: U+2070, U+2071, U+2074 to U+208E, U+2090 to
#     U+209C
#   - arrows, mathematical operators, and technical symbols: U+2190 to U+23FF
#   - box drawing, shapes, symbols, and dingbats: U+2500 to U+27FF
#   - emoji and pictographs: U+1F300 to U+1FAFF
#
# The ranges are written out, not taken from Perl's Unicode tables, so every
# Perl gives the same answer. Widening the set later breaks no caller, and
# narrowing it would, so it starts narrow. What it leaves out on purpose:
#
#   - letters of other scripts, and the Greek ones that pass for Latin ones
#   - the carriage return
#   - U+200D and U+FE0F, which some emoji carry. An exemption for them would
#     be a place to hide text.
#
# It is not a full check for look-alikes: U+2212 still passes for a hyphen and
# U+2215 for a slash, say.
#
# A file has to be UTF-8, so a binary file fails. File names are checked too.
# A symlink or a submodule fails, because what an agent reads through it is
# not in this tree's files. So does a file with an attribute that has Git
# change it on checkout or in an archive: `filter`, `working-tree-encoding`,
# `ident`, `export-subst`, or `eol=crlf`.
#
# The check reads the index: that is what a commit takes, and in a fresh CI
# checkout it equals HEAD. It reads the whole `skills/` tree, so it needs no
# base revision and no history.
set -euo pipefail

if [ $# -ne 0 ]; then
  echo "usage: $(basename "$0")" >&2
  exit 2
fi

fail() {
  echo "skill character check: $1" >&2
  exit 2
}

command -v perl >/dev/null || fail "needs perl on PATH."
toplevel=$(git rev-parse --show-toplevel 2>/dev/null) || fail "must run inside a git working tree."
cd "$toplevel"

tmpdir="${TMPDIR:-/tmp}"
work=$(mktemp -d "${tmpdir%/}/skill-characters.XXXXXXXXXX")
trap 'rm -rf "$work"' EXIT

# For each line of stdin that holds anything else, prints `<line>: ` and then
# `not valid UTF-8` or each codepoint once, in the order they appear. With the
# argument `name`, stdin is one line, so a newline in it is a finding. Perl
# because macOS `grep` has no `-P`.
# shellcheck disable=SC2016 # the variables are Perl's
scan='
  binmode STDIN;
  local $/;
  my $text = <STDIN>;
  my @ranges = qw(9 20-7E A1-AC AE-FF 393-394 398 39B 39E 3A0 3A3 3A6 3A8-3A9
    3B1-3B8 3BB-3BC 3BE 3C0-3C4 3C6 3C8-3C9 2010-2027 2030-205E
    2070-2071 2074-208E 2090-209C 2190-23FF 2500-27FF 1F300-1FAFF);
  my $allowed = join "", map { s/([0-9A-F]+)/\\x{$1}/gr } @ranges;
  my @lines = $ARGV[0] eq "name" ? ($text) : split /\n/, $text;
  my $number = 0;
  for my $line (@lines) {
    $number++;
    unless (utf8::decode($line)) {
      print "$number: not valid UTF-8\n";
      next;
    }
    my (%seen, @found);
    while ($line =~ /([^$allowed])/g) {
      push @found, sprintf("U+%04X", ord $1) unless $seen{$1}++;
    }
    print "$number: @found\n" if @found;
  }
'

# scan <lines|name>, on stdin. A failure ends the run through `set -e`.
scan() {
  perl -e "$scan" "$1" || fail "perl failed on $qpath."
}

# `skills`, not `skills/`, so a `skills` that is itself a symlink is listed.
# In any case, because `Skills/` lands in the same directory on macOS and
# Windows.
git ls-files --stage -z -- ':(icase)skills' > "$work/files" || fail "git ls-files failed."
: > "$work/paths"

status=0
advice=0
while IFS= read -r -d '' entry; do
  # <mode> <object> <stage>TAB<path>
  path="${entry#*$'\t'}"
  read -r mode object _ <<< "${entry%%$'\t'*}"
  printf -v qpath '%q' "$path"

  found=$(printf '%s' "$path" | scan name)
  if [ -n "$found" ]; then
    echo "$qpath: ${found#*: } in the name" >&2
    advice=1
  fi

  case "$mode" in
    120000) kind=symlink ;;
    160000) kind=submodule ;;
    *) kind="" ;;
  esac
  if [ -n "$kind" ]; then
    echo "$qpath: a $kind, which this check does not follow" >&2
    status=1
    continue
  fi
  printf '%s\0' "$path" >> "$work/paths"

  git cat-file blob "$object" > "$work/blob" 2>/dev/null || fail "cannot read $qpath from the index."
  found=$(scan lines < "$work/blob")
  while IFS= read -r finding; do
    [ -n "$finding" ] || continue
    echo "$qpath:$finding" >&2
    advice=1
  done <<< "$found"
done < "$work/files"

# <path> NUL <attribute> NUL <value> NUL, for each path and attribute.
git check-attr --cached -z --stdin filter working-tree-encoding ident export-subst eol \
  < "$work/paths" > "$work/attrs" \
  || fail "git check-attr failed."
while IFS= read -r -d '' path && IFS= read -r -d '' attr && IFS= read -r -d '' value; do
  case "$attr:$value" in
    *:unspecified | *:unset | eol:lf) continue ;;
  esac
  printf -v qpath '%q' "$path"
  echo "$qpath: the $attr attribute, so what a reader gets can differ from this file" >&2
  status=1
done < "$work/attrs"

# `git check-attr` prints the same word for a filter with one of these names as
# for a filter that is off. Exit 1 is no match.
rc=0
git grep --cached -lE 'filter=(unset|unspecified)' -- \
  .gitattributes ':(icase,glob)skills/**/.gitattributes' > "$work/named" || rc=$?
[ "$rc" -le 1 ] || fail "git grep failed."
while IFS= read -r file; do
  echo "$file: a filter named unset or unspecified, which Git reports as no filter" >&2
  status=1
done < "$work/named"

if [ "$advice" -ne 0 ]; then
  echo "A skill may hold only tab, newline, printable ASCII, and a fixed set of other visible characters. Remove or replace the rest." >&2
  status=1
fi
exit "$status"
