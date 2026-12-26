#!/usr/bin/env bash
# Tests for git-addmatch in a throwaway git repo. Needs grepdiff (patchutils).
# Run: bin/git-addmatch.test.sh
set -uo pipefail

addmatch=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/git-addmatch
mkdir -p /var/tmp/claude
T=$(mktemp -d /var/tmp/claude/git-addmatch-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

git init -q "$T/repo"
cd "$T/repo" || exit 1
mkdir sub
seq 1 20 | tee a.txt b.txt >sub/c.txt
git add .
git commit -qm init
for f in a.txt b.txt sub/c.txt; do
  sed -i -e '3s/.*/foo bar/' -e '15s/.*/foo only/' "$f"
done

fail=0
check() { # description expected actual
  if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
# Staged new lines as "file:line|file:line".
staged() {
  git diff --cached -U0 | awk '/^\+\+\+ b\//{f = substr($0, 7); next} /^\+/{print f ":" substr($0, 2)}' | paste -sd'|'
}
try() { git reset -q; (cd "$1" && shift && "$addmatch" "$@") >/dev/null 2>&1; rc=$?; }

try . 'foo bar'
check "a pattern with a space matches the whole pattern" "a.txt:foo bar|b.txt:foo bar|sub/c.txt:foo bar" "$(staged)"
try . 'foo only' -- a.txt
check "-- <path> stages only in that path" "a.txt:foo only" "$(staged)"
try . 'foo bar' -- b.txt sub
check "-- takes several paths" "b.txt:foo bar|sub/c.txt:foo bar" "$(staged)"
try sub 'foo bar' -- c.txt
check "a path is relative to the current folder" "sub/c.txt:foo bar" "$(staged)"
try . foo a.txt
check "a path without -- is refused and stages nothing" "64 " "$rc $(staged)"

exit "$fail"
