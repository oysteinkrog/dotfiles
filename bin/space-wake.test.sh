#!/bin/bash
# Test for space-wake: it finds the terminals of a space through hc, also while the herdr-app window
# is closed. Runs only the functions space_terms and space_name with a stand-in for hc; it starts and stops nothing.
here=$(cd "$(dirname "$0")" && pwd)
script=${1:-$here/space-wake}
fail=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
source <(grep -E '^space_(terms|name)\(\) \{' "$script")
hc() { echo "$*" >&3; printf '%s\n' "$answer"; }
exec 3>/dev/null
SPACE=sp1
answer='{"terminals":[{"address":"t5"},{"address":"home/t6"},{"address":"t7"}]}'
ok 'local terminals only' "$(space_terms | tr '\n' ' ')" 't5 t7 '
answer='{"terminals":[]}'
ok 'an empty space gives nothing' "$(space_terms)" ''
answer=''
ok 'no answer from hc gives nothing' "$(space_terms)" ''
ok 'asks for this space by its label' "$({ space_terms >/dev/null; } 3>&1)" 'ls --json --label herdr.space=sp1'
answer='{"terminals":[{"address":"t5"},{"address":"t7","where":"my space / 1"}]}'
ok 'the name of the space' "$(space_name)" 'my space'
answer='{"terminals":[]}'
ok 'no name without a terminal' "$(space_name)" ''
ok 'no question to the herdr-app window' "$(grep -c 'herdr-app ls' "$script")" 0
ok 'the script parses' "$(bash -n "$script" 2>&1)" ''
exit $fail
