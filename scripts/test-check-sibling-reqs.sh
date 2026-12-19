#!/usr/bin/env bash
#
# Self-test for scripts/check-sibling-reqs.sh and
# actions/sibling-reqs/action.yml.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/check-sibling-reqs.sh"
ACTION_YML="$REPO_ROOT/actions/sibling-reqs/action.yml"
tmpdir="${TMPDIR:-/tmp}"
TMPDIR_ROOT="$(mktemp -d "${tmpdir%/}/check-sibling-reqs.XXXXXXXXXX")"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

failures=0

expect_cmd() {
  local label="$1"
  local want="$2"
  local dir="$3"
  shift 3
  local got=0
  local out
  out="$(cd "$dir" && "$@" 2>&1)" || got=$?
  if [ "$got" -ne "$want" ]; then
    echo "FAIL [$label]: expected exit $want, got $got" >&2
    echo "  output: $out" >&2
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
  expect_cmd "action: $label" "$want" "$dir" env GITHUB_ACTION_PATH="$REPO_ROOT/actions/sibling-reqs" bash "$ACTION_RUN"
}

write_crate() {
  local dir="$1"
  local name="$2"
  local version="$3"
  local extra="${4:-}"
  mkdir -p "$dir/src"
  printf 'pub fn f() {}\n' > "$dir/src/lib.rs"
  cat > "$dir/Cargo.toml" <<EOF
[package]
name = "$name"
version = "$version"
edition = "2021"
$extra
EOF
}

# 1. Single-crate repo is a no-op (exits 0).
single="$TMPDIR_ROOT/single"
write_crate "$single" solo "0.1.0"
expect_exit "single crate" 0 "$single"
expect_action_exit "single crate" 0 "$single"

# 2. Unexpected CLI argument exits 2.
expect_exit "unexpected arg" 2 "$single" --unknown

# 3. Multi-crate workspace with exact / caret / equals requirements passes.
ws="$TMPDIR_ROOT/ws"
mkdir -p "$ws/crates"
cat > "$ws/Cargo.toml" <<'EOF'
[workspace]
members = ["crates/*"]
resolver = "2"
EOF
write_crate "$ws/crates/core" "demo-core" "0.2.1+build.7"
write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
demo-core = { path = "../core", version = "0.2.1" }
'
expect_exit "exact version with build metadata" 0 "$ws"
expect_action_exit "exact version with build metadata" 0 "$ws"

write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
demo-core = { path = "../core", version = "^0.2.1" }
'
expect_exit "caret version passes" 0 "$ws"

write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
demo-core = { path = "../core", version = "=0.2.1" }
'
expect_exit "equals version passes" 0 "$ws"

# 4. Stale, short, and tilde requirements fail (exit 1).
write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
demo-core = { path = "../core", version = "0.2.0" }
'
expect_exit "stale patch version fails" 1 "$ws"
expect_action_exit "stale patch version fails" 1 "$ws"

write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
demo-core = { path = "../core", version = "0.2" }
'
expect_exit "short minor version fails" 1 "$ws"

write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
demo-core = { path = "../core", version = "~0.2.1" }
'
expect_exit "tilde version fails" 1 "$ws"

# 5. Build-dependency stale version fails; dev-dependency stale version passes.
write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[build-dependencies]
demo-core = { path = "../core", version = "0.2.0" }
'
expect_exit "stale build-dependency fails" 1 "$ws"

write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dev-dependencies]
demo-core = { path = "../core", version = "0.2.0" }
'
expect_exit "stale dev-dependency ignored" 0 "$ws"

# 6. Unpublishable crate (publish = false) is ignored.
write_crate "$ws/crates/app" "demo-app" "0.1.0" 'publish = false

[dependencies]
demo-core = { path = "../core", version = "0.2.0" }
'
expect_exit "unpublishable crate ignored" 0 "$ws"

# 7. Renamed sibling dependency is still checked by package name.
write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
core_alias = { package = "demo-core", path = "../core", version = "0.2.0" }
'
expect_exit "stale renamed dependency fails" 1 "$ws"

write_crate "$ws/crates/app" "demo-app" "0.1.0" '
[dependencies]
core_alias = { package = "demo-core", path = "../core", version = "0.2.1" }
'
expect_exit "current renamed dependency passes" 0 "$ws"

if [ "$failures" -ne 0 ]; then
  echo "$failures test(s) failed." >&2
  exit 1
fi
echo "All check-sibling-reqs.sh and actions/sibling-reqs tests passed."
