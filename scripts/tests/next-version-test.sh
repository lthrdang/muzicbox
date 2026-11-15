#!/usr/bin/env bash
# Fixture tests for scripts/next-version.sh. Needs bash and git only (runs on Linux CI and on macOS).
# Usage: scripts/tests/next-version-test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."

SCRIPT="$PWD/scripts/next-version.sh"
failures=0
cases=0

# check NAME EXPECTED BASE MESSAGE... — each MESSAGE is one full commit message.
check() {
  local name="$1" expected="$2" base="$3" actual
  shift 3
  cases=$((cases + 1))
  actual="$( (if (($# > 0)); then printf '%s\0' "$@"; fi) | bash "$SCRIPT" --stdin "$base")" || actual="<exit $?>"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected '${expected}', got '${actual}'"
    failures=$((failures + 1))
  fi
}

# Patch
check "fix → patch" 0.0.4 0.0.3 "fix: keep the mic muted at launch"
check "fix(scope) → patch" 1.2.4 1.2.3 "fix(remote): reject an empty PIN"
check "perf → patch" 1.2.4 1.2.3 "perf(dsp): vectorize the EQ"

# Minor
check "feat → minor" 0.1.0 0.0.3 "feat: record the mix"
check "feat(scope) → minor, resets patch" 1.3.0 1.2.3 "feat(recording): add M4A"
check "feat beats fix" 1.3.0 1.2.3 "fix: a" "feat: b" "fix: c"

# Breaking
check "feat! in 0.x → minor" 0.1.0 0.0.3 "feat!: drop the old preset format"
check "fix(scope)! in 0.x → minor" 0.5.0 0.4.2 "fix(remote)!: change the API"
check "chore! in 0.x → minor" 0.1.0 0.0.3 "chore!: drop macOS 13"
check "feat! from 1.x → major" 2.0.0 1.4.2 "feat!: drop the old preset format"
check "refactor(scope)! from 1.x → major" 2.0.0 1.4.2 "refactor(core)!: rename the settings keys"
check "BREAKING CHANGE footer in 0.x → minor" 0.1.0 0.0.3 \
  $'fix: rename a key\n\nBody text.\n\nBREAKING CHANGE: old settings are reset'
check "BREAKING CHANGE footer from 1.x → major" 2.0.0 1.0.0 \
  $'fix: rename a key\n\nBREAKING CHANGE: old settings are reset'
check "BREAKING-CHANGE footer from 1.x → major" 2.0.0 1.0.0 \
  $'chore: rename a key\n\nBREAKING-CHANGE: old settings are reset'
check "breaking beats feat" 2.0.0 1.9.9 "feat: a" "fix!: b" "chore: c"

# No release
check "chore only → nothing" "" 0.0.3 "chore: tidy"
check "ci only → nothing" "" 0.0.3 "ci: build, test and release from Conventional Commits"
check "all non-releasing types → nothing" "" 1.2.3 \
  "docs: a" "chore: b" "ci: c" "test: d" "refactor: e" "style: f" "build: g" "chore(deps): h"
check "no commits → nothing" "" 1.2.3
check "merge and plain subjects → nothing" "" 0.0.3 \
  $'Merge pull request #10 from lthrdang/fix/installer\n\nReplace a pre-rename bundle' \
  "Fix autotune buzz" "Bump version to 0.0.2"
check "uppercase type is not conventional" "" 0.0.3 "Feat: something" "FIX: something"
check "missing space after colon → nothing" "" 0.0.3 "fix:no space"
check "type in the body does not count" "" 0.0.3 $'chore: a\n\nfeat: this is body text'
check "BREAKING CHANGE inside a line does not count" "" 1.0.0 \
  $'docs: explain\n\nA note about BREAKING CHANGE: footers.'

# Messages separated by git log's newline after the NUL byte
cases=$((cases + 1))
actual="$(printf 'chore: a\n\0\nfeat: b\n\0\n' | bash "$SCRIPT" --stdin 0.0.3)"
if [[ "$actual" == "0.1.0" ]]; then echo "ok   git log separators"; else
  echo "FAIL git log separators: got '$actual'"; failures=$((failures + 1)); fi

# Invalid base version
cases=$((cases + 1))
if printf 'fix: a\0' | bash "$SCRIPT" --stdin 1.2 >/dev/null 2>&1; then
  echo "FAIL invalid base is rejected"; failures=$((failures + 1))
else echo "ok   invalid base is rejected"; fi

# Git mode, in a throwaway repository with a copy of the script.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/scripts"
cat "$SCRIPT" >"$TMP/scripts/next-version.sh"
g() { git -C "$TMP" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
g init -q
commit() { g commit -q --allow-empty -m "$1"; }

# git_check NAME EXPECTED [ARG] — runs the copy in git mode.
git_check() {
  local name="$1" expected="$2" actual
  cases=$((cases + 1))
  actual="$(bash "$TMP/scripts/next-version.sh" ${3:+"$3"})" || actual="<exit $?>"
  if [[ "$actual" == "$expected" ]]; then echo "ok   $name"; else
    echo "FAIL $name: expected '$expected', got '$actual'"; failures=$((failures + 1)); fi
}

commit "Initial import"
commit "ci: add workflows"
git_check "git: no tag, ci only → nothing" ""
git_check "git: no tag → base 0.0.3" 0.0.3 --base
commit "fix: first fix"
git_check "git: no tag, fix → 0.0.4" 0.0.4
g tag v0.0.4
git_check "git: nothing since the tag → nothing" ""
git_check "git: base is the last tag" 0.0.4 --base
commit "feat: a feature"
g tag not-a-version
g tag v9.9.9-rc1
git_check "git: feat since v0.0.4 → 0.1.0 (other tags ignored)" 0.1.0
g tag v0.1.0
g tag v1.0.0
commit "fix: after 1.0"
git_check "git: newest of several tags wins" 1.0.1
g tag v1.0.1
g checkout -q HEAD~1
git_check "git: HEAD behind a newer release tag → refused" "<exit 2>"

echo "$((cases - failures))/$cases passed"
((failures == 0))
