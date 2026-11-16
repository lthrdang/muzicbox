#!/usr/bin/env bash
# Prints the next release version (MAJOR.MINOR.PATCH) computed from Conventional Commits, or nothing
# when the commits since the last release do not warrant one.
#
# Usage: scripts/next-version.sh                 commits since the last vX.Y.Z tag reachable from HEAD
#        scripts/next-version.sh --base          the version the next one is computed from
#        scripts/next-version.sh --stdin BASE    commit messages on stdin, each terminated by a NUL byte
#                                                (as `git log --format=%B%x00` prints them)
#
# Rules (the commit subject is the first line of each message):
#   `type!:` or `type(scope)!:` subject, or a `BREAKING CHANGE:` footer  → major (minor while 0.x)
#   `feat:`                                                              → minor
#   `fix:` / `perf:`                                                     → patch
#   anything else (docs, chore, ci, test, refactor, style, build, or a
#   non-conventional subject such as "Merge pull request …")             → no release
# Types are lowercase. With no vX.Y.Z tag yet, the base is DEFAULT_BASE.
set -euo pipefail

DEFAULT_BASE="0.0.3"
SEMVER_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
SUBJECT_RE='^([a-z]+)(\([^()]*\))?(!)?: .'
BREAKING_RE='^BREAKING[ -]CHANGE: .'

die() { echo "next-version: $*" >&2; exit 2; }

# Reads NUL-terminated commit messages on stdin; prints 0 (none), 1 (patch), 2 (minor) or 3 (major).
bump_level() {
  local level=0 msg subject line
  while IFS= read -r -d '' msg || [[ -n "${msg:-}" ]]; do
    # git log separates entries with a newline after the NUL; drop leading blank lines.
    while [[ "$msg" == $'\n'* ]]; do msg="${msg#$'\n'}"; done
    subject="${msg%%$'\n'*}"
    if [[ "$subject" =~ $SUBJECT_RE ]]; then
      if [[ -n "${BASH_REMATCH[3]}" ]]; then
        level=3
      else
        case "${BASH_REMATCH[1]}" in
          feat) if (( level < 2 )); then level=2; fi ;;
          fix | perf) if (( level < 1 )); then level=1; fi ;;
        esac
      fi
    fi
    # A breaking-change footer counts in any commit, conventional subject or not.
    while IFS= read -r line; do
      if [[ "$line" =~ $BREAKING_RE ]]; then level=3; fi
    done <<<"${msg#"$subject"}"
    msg=""
  done
  echo "$level"
}

# bump BASE LEVEL → prints the next version, or nothing for level 0.
bump() {
  local base="$1" level="$2" major minor patch
  [[ "$base" =~ $SEMVER_RE ]] || die "base version '$base' is not MAJOR.MINOR.PATCH"
  major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
  # Before 1.0.0 a breaking change bumps the minor version.
  if (( level == 3 && major == 0 )); then level=2; fi
  case "$level" in
    0) return 0 ;;
    1) echo "$major.$minor.$((patch + 1))" ;;
    2) echo "$major.$((minor + 1)).0" ;;
    3) echo "$((major + 1)).0.0" ;;
    *) die "internal error: level $level" ;;
  esac
}

# Prints the newest vX.Y.Z tag in the output of `git tag --list ARGS…`, or nothing.
newest_tag() {
  local tags tag
  tags="$(git tag --list 'v*' --sort=-v:refname "$@")" # a git failure stops the script here
  while IFS= read -r tag; do
    if [[ "${tag#v}" =~ $SEMVER_RE ]]; then echo "$tag"; return 0; fi
  done <<<"$tags"
}

case "${1:-}" in
  --stdin)
    [[ $# -eq 2 ]] || die "usage: next-version.sh --stdin BASE"
    bump "$2" "$(bump_level)"
    ;;
  --base | "")
    [[ $# -le 1 ]] || die "usage: next-version.sh [--base | --stdin BASE]"
    cd "$(dirname "$0")/.."
    git rev-parse --verify --quiet HEAD >/dev/null || die "not in a git repository with commits"
    # A shallow clone would hide tags and history and silently fall back to the default base.
    [[ "$(git rev-parse --is-shallow-repository)" == false ]] || die "shallow clone; fetch the full history"
    tag="$(newest_tag --merged HEAD)"
    # HEAD behind a newer release (a re-run of an old push, a force-push): computing from the older
    # tag would produce a stale, lower version. Refuse instead.
    newest="$(newest_tag)"
    if [[ -n "$newest" && "$newest" != "$tag" ]]; then
      die "HEAD does not contain the newest release tag $newest (last reachable: ${tag:-none})"
    fi
    base="${tag#v}"
    base="${base:-$DEFAULT_BASE}"
    if [[ "${1:-}" == "--base" ]]; then echo "$base"; exit 0; fi
    range="HEAD"
    if [[ -n "$tag" ]]; then range="$tag..HEAD"; fi
    level="$(git log --no-show-signature --format='%B%x00' "$range" | bump_level)"
    bump "$base" "$level"
    ;;
  *)
    die "usage: next-version.sh [--base | --stdin BASE]"
    ;;
esac
