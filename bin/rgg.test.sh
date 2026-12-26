#!/usr/bin/env bash
# Tests for rgg in a throwaway folder. Run: bin/rgg.test.sh
set -uo pipefail

rgg=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/rgg
mkdir -p /var/tmp/claude
T=$(mktemp -d /var/tmp/claude/rgg-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
cd "$T" || exit 1

mkdir -p video-tool .git/refs .config
touch video-tool/video-a.txt video-tool/other.txt .git/refs/video-branch .config/video.conf 'my video.txt'

fail=0
check() { # description expected actual
  if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
found() { "$rgg" "$1" 2>/dev/null | sort | paste -sd'|'; }

check "finds files when a folder here has a matching name" \
  ".config/video.conf|my video.txt|video-tool/video-a.txt" "$(found video)"
check "a pattern with a space" "my video.txt" "$(found 'my vid')"
check "leaves out .git" "" "$(found video-branch)"
check "no match gives exit 1" "1" "$("$rgg" nothing-here >/dev/null 2>&1; echo $?)"

exit "$fail"
