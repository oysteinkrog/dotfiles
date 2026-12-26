#!/usr/bin/env bash
# Tests for mac-ssh and the scripts that call it, with a made-up `ssh` first on PATH.
# No network and no Mac. Run: mac-ssh.test.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ios=$here/../../ios-build-deploy/scripts
mkdir -p /var/tmp/claude
T=$(mktemp -d /var/tmp/claude/mac-ssh-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home/.claude/skills"
ln -s "$here/.." "$T/home/.claude/skills/mac-remote"
export HOME=$T/home PATH=$T/bin:$PATH MAC_REMOTE_ENV=$T/env

cat >"$MAC_REMOTE_ENV" <<'EOF'
MAC_HOST=mac.invalid
MAC_USER=nobody
IOS_DEVICE_DEFAULT=device-1
IOS_DD_DEVICE=/dd
IOS_SCHEME=App
EOF

# Each call takes the next line of $T/plan: "<exit code> <output>". The last line repeats.
# A plan line "hang" sleeps until the time limit.
cat >"$T/bin/ssh" <<EOF
#!/usr/bin/env bash
echo "\${@: -1}" >>"$T/calls"
n=\$(wc -l <"$T/calls")
line=\$(sed -n "\${n}p" "$T/plan")
[[ -n \$line ]] || line=\$(tail -n 1 "$T/plan")
[[ \$line == hang ]] && exec $(command -v sleep) 30
[[ \$line == *' '* ]] && echo "\${line#* }"
exit "\${line%% *}"
EOF
printf '#!/bin/sh\nexit 0\n' >"$T/bin/sleep"
chmod +x "$T/bin/ssh" "$T/bin/sleep"

fail=0
check() { # description expected actual
  if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
# Runs a script with a plan and sets out, rc and calls.
try() { # plan command...
  printf '%b\n' "$1" >"$T/plan"; shift
  : >"$T/calls"
  out=$("$@" 2>"$T/err"); rc=$?
  calls=$(wc -l <"$T/calls")
}

try '0 hello' "$here/mac-ssh" true
check "success: exit 0, one call" "0 1 hello" "$rc $calls $out"

try '65 BUILD FAILED' "$here/mac-ssh" build
check "failed command: its own exit code and output" "65 1 BUILD FAILED" "$rc $calls $out"

try '1 test timed out' "$here/mac-ssh" build
check "failed command that prints 'timed out' runs once" "1 1" "$rc $calls"

try '255 server: Connection refused' "$here/mac-ssh" build
check "remote 255 with an error text of its own runs once" "255 1" "$rc $calls"

refused='255 ssh: connect to host mac.invalid port 22: Connection refused'
try "$refused" "$here/mac-ssh" -n 3 build
check "never connected: 69 after every attempt" "69 3" "$rc $calls"

for text in 'ssh: connect to host mac.invalid port 22: No route to host' \
  'ssh: Could not resolve hostname mac.invalid: Name or service not known' \
  'Connection timed out during banner exchange' \
  'kex_exchange_identification: read: Connection reset by peer'; do
  try "255 $text\n0 up" "$here/mac-ssh" build
  check "connects on attempt 2 after: ${text:0:45}" "0 2 up" "$rc $calls $out"
done

try '255 nobody@mac.invalid: Permission denied (publickey).' "$here/mac-ssh" build
check "login refused: 255, no retry" "255 1" "$rc $calls"

try '255 client_loop: send disconnect: Broken pipe' "$here/mac-ssh" build
check "link dropped during the command: 255, not run twice" "255 1" "$rc $calls"

try 'hang' "$here/mac-ssh" -t 1 build
check "time limit: 124, no retry" "124 1" "$rc $calls"
check "time limit: the message says so" "1" "$(grep -c 'time limit of 1 s' "$T/err")"

# Calls of mac-gui-run: write, chmod, launch, poll..., log, clean up.
try '0\n0\n0 launched\n1\n0 7\n0 log text\n0' "$here/mac-gui-run" 'exit 7'
check "mac-gui-run waits while there is no marker, then gives its code" "7 log text 7" "$rc $(xargs <<<"$out") $calls"

try '0\n0\n0 launched\n255 client_loop: send disconnect: Broken pipe\n0 0\n0 log text\n0' "$here/mac-gui-run" true
check "mac-gui-run polls again after a dropped link" "0 log text" "$rc $(xargs <<<"$out")"

try '0 transportType: wired\n255 client_loop: send disconnect: Broken pipe' "$ios/ios-install" -w 0
check "ios-install does not say installed after a dropped link" "255 0" "$rc $(grep -c '^installed$' <<<"$out")"

try '0 transportType: wired\n0 App installed:' "$ios/ios-install" -w 0
check "ios-install still reports a good install" "0 1" "$rc $(grep -c '^installed$' <<<"$out")"

exit "$fail"
