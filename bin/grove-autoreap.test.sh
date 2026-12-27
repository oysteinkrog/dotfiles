#!/usr/bin/env bash
# Tests for grove-autoreap with fake lanes made by the real grove binary.
# Everything lives under /var/tmp/claude/grove-autoreap-test.<pid>, with HOME
# and the XDG dirs pointed there, so the real registry and state are never read.
# Run: bin/grove-autoreap.test.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
reap=$here/grove-autoreap
real_grove=$(command -v grove) || { echo "grove not on PATH" >&2; exit 1; }

T=/var/tmp/claude/grove-autoreap-test.$$
mkdir -p "$T"
pids=()
cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
  rm -rf "$T"
}
trap cleanup EXIT

export HOME=$T/home XDG_CONFIG_HOME=$T/home/.config XDG_STATE_HOME=$T/home/.local/state \
  XDG_DATA_HOME=$T/home/.local/share XDG_CACHE_HOME=$T/home/.cache XDG_RUNTIME_DIR=$T/run
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$XDG_CONFIG_HOME/grove" "$XDG_STATE_HOME" "$XDG_RUNTIME_DIR/heavy-build.jobs" "$XDG_RUNTIME_DIR/heavy-build.queue"
git config --global init.defaultBranch master

W=$T/work
git init -q --bare "$T/origin.git"
git init -q "$W/master"
git -C "$W/master" commit -q --allow-empty -m init
git -C "$W/master" remote add if "$T/origin.git"
git -C "$W/master" remote add my "$T/origin.git"
git -C "$W/master" push -q if master
git -C "$W/master" fetch -q if
mkdir -p "$W/.grove"
echo '{"schema_version":1,"projects":{}}' >"$W/.grove/registry.json"
cat >"$XDG_CONFIG_HOME/grove/repos.json" <<EOF
{"schema_version":1,"default_repo":"t","repos":{"t":{"main_repo":"$W/master","work_dir":"$W","dir_prefix":"","upstream_remote":"if","fork_remote":"my","default_base":"master","issue_prefix":"T"}}}
EOF

# A grove wrapper that reports owners from $T/alive as alive.
cat >"$T/grove" <<EOF
#!/usr/bin/env bash
if [[ \${1:-} == who ]] && grep -qx "\${2:-}" "$T/alive" 2>/dev/null; then
  printf 'tag:          %s\nstatus:       alive\nsession:      owner-s\nagent:        OwnerAgent\n' "\$2"
  exit 0
fi
exec "$real_grove" "\$@"
EOF
chmod +x "$T/grove"
touch "$T/alive"

lane() { # tag ttl
  (cd "$W/master" && "$real_grove" new "$1" --ephemeral --ttl "$2" --no-fetch >/dev/null 2>&1) \
    || { echo "could not make lane $1" >&2; exit 1; }
}
lp() { echo "$W/.scratch/$1"; }

lane clean 1s
lane clean-2 1s          # name shares a prefix with "clean"
lane dirty 1s
lane unpushed 1s
lane inuse 1s
lane hb 1s
lane owned 1s
lane frozen 1s
lane fresh 14d
lane pushed 1s
lane results 1s
lane empty-dir 1s
lane testout 1s
lane shots 1s
lane trace 1s
lane queued 1s
lane built 1s
lane env 1s
lane take 1s
lane logs 1s
lane nested 1s
lane loosebin 1s
lane trackedbin 1s

# Ignored files, as in a lane that ran tests. An empty artifacts/ keeps nothing.
printf '%s\n' '/artifacts/' '.env' '*.take' 'logs/' 'nested/' 'bin/' 'obj/' 'target/' '__pycache__/' '*.secret' >>"$W/master/.git/info/exclude"
# Only build output: goes. A cache with its own .gitignore is listed file by file.
mkdir -p "$(lp built)/src/a/bin/x" "$(lp built)/src/a/obj" "$(lp built)/target/debug" "$(lp built)/.pytest_cache/v" "$(lp built)/p/__pycache__"
for f in src/a/bin/x/a.dll src/a/obj/a.o target/debug/a .pytest_cache/README.md .pytest_cache/v/c p/__pycache__/a.pyc; do echo x >"$(lp built)/$f"; done
echo '*' >"$(lp built)/.pytest_cache/.gitignore"
echo x >"$(lp env)/.env"
mkdir -p "$(lp take)/data dir"; echo x >"$(lp take)/data dir/swing.take"
mkdir -p "$(lp logs)/src/logs"; echo x >"$(lp logs)/src/logs/run.txt"
git init -q "$(lp nested)/nested/repo"
git -C "$(lp nested)/nested/repo" commit -q --allow-empty -m only-here
# git tracks a file in tools/bin, so an ignored file there is not build output.
mkdir -p "$(lp trackedbin)/tools/bin/sub"
echo x >"$(lp trackedbin)/tools/bin/run.sh"
git -C "$(lp trackedbin)" add -f tools/bin/run.sh
git -C "$(lp trackedbin)" commit -q -m tool
git -C "$(lp trackedbin)" push -q my HEAD:refs/heads/tracked-bin
echo x >"$(lp trackedbin)/tools/bin/sub/a.secret"
# A file named like a build folder is not a build folder.
echo x >"$(lp loosebin)/target.secret"
mkdir -p "$(lp results)/artifacts/run 1" "$(lp empty-dir)/artifacts/run 1"
echo passed >"$(lp results)/artifacts/run 1/result.txt"
# Plain test output does not keep a lane; a picture, trace or recording in it does.
mkdir -p "$(lp testout)/artifacts/wine-tests/results-A" "$(lp testout)/artifacts/wine-tests_b" "$(lp testout)/artifacts/bin"
echo ok >"$(lp testout)/artifacts/wine-tests/results-A/a.trx"
echo ok >"$(lp testout)/artifacts/wine-tests_b/run.log"
echo ok >"$(lp testout)/artifacts/bin/tool.bin"
mkdir -p "$(lp shots)/artifacts/wine-tests/results-A" "$(lp shots)/artifacts/save-lab"
echo x >"$(lp shots)/artifacts/wine-tests/results-A/a.PNG"
echo x >"$(lp shots)/artifacts/save-lab/notes.txt"
mkdir -p "$(lp trace)/artifacts/wine-tests/traces"
echo x >"$(lp trace)/artifacts/wine-tests/traces/a.txt"
# A fake jobd queue with one waiting job in "queued", and one in a lane whose
# name only starts like "clean".
cat >"$T/job" <<EOF
#!/usr/bin/env bash
[[ -e "$T/job-down" ]] && exit 69
if [[ -e "$T/job-once" ]]; then [[ -e "$T/job-asked" ]] && exit 69; touch "$T/job-asked"; fi
printf '{"jobs":[{"id":"1","state":"waiting","cwd":"%s","lane":null,"argv":["x"]},{"id":"2","state":"waiting","cwd":"/x","lane":null,"argv":["sh","-c","cd %s && y"]},{"id":"3","state":"waiting","cwd":"%s-x/src","lane":null,"argv":["x"]}]}' "$(lp queued)/src" "$(lp hb)" "$(lp clean)"
EOF
chmod +x "$T/job"
echo scratch >"$(lp dirty)/notes.txt"
git -C "$(lp unpushed)" commit -q --allow-empty -m local-only
git -C "$(lp pushed)" commit -q --allow-empty -m pushed
git -C "$(lp pushed)" push -q my HEAD:refs/heads/pushed-branch
git -C "$W/master" fetch -q my
(cd "$(lp inuse)" && exec sleep 600) & pids+=($!)
(cd "$(lp clean-2)" && exec sleep 600) & pids+=($!)
printf 'heavy-build-x 1 1 1 1 1 1 1 1 0 normal tree:%s\n' "$(lp hb)" >"$XDG_RUNTIME_DIR/heavy-build.jobs/heavy-build-x"
printf 'q\nnormal 8 8 600 tree:%s-other\n' "$(lp clean)" >"$XDG_RUNTIME_DIR/heavy-build.queue/1-q"
echo owned >"$T/alive"
(cd "$W/master" && "$real_grove" freeze frozen >/dev/null 2>&1)
sleep 2

S=$T/state
run() {
  GROVE_AUTOREAP_GROVE=$T/grove GROVE_AUTOREAP_STATE=$S GROVE_AUTOREAP_JOB=$T/job \
    GROVE_AUTOREAP_LOCK=$T/delete.lock GROVE_AUTOREAP_HOUR=${HOUR:-23} "$@" "$reap"
}
column() { awk -F'\t' -v t="$1" -v c="$2" '$1 == t {print $c}' "$(ls -t "$S"/report-*.tsv | head -1)"; }
# "verdict/reason" for a tag in the newest report. The owner of a test lane is
# gone or unknown depending on the environment, so owner-* reasons become owner.
verdict() {
  awk -F'\t' -v t="$1" '$1 == t {sub(/^owner-(gone|unknown|dormant)$/, "owner", $3); print $2 "/" $3}' \
    "$(ls -t "$S"/report-*.tsv | head -1)"
}

fail=0
check() { # description expected actual
  if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}

registry_before=$(md5sum <"$W/.grove/registry.json")
out=$(run env GROVE_AUTOREAP_MODE=report)
echo "  $out"
check "report: clean lane would be removed" "reap/owner" "$(verdict clean)"
check "report: process in clean-2 keeps it" "keep/in-use" "$(verdict clean-2)"
check "report: untracked file keeps lane" "keep/dirty" "$(verdict dirty)"
check "report: local-only commit keeps lane" "keep/unpushed" "$(verdict unpushed)"
check "report: process cwd keeps lane" "keep/in-use" "$(verdict inuse)"
check "report: heavy-build lock key keeps lane" "keep/heavy-build" "$(verdict hb)"
check "report: alive owner needs a notice" "notice/owner-alive" "$(verdict owned)"
check "report: frozen lane is kept" "keep/frozen" "$(verdict frozen)"
check "report: unexpired lane is not a candidate" "" "$(verdict fresh)"
check "report: commit pushed to the fork counts as pushed" "reap/owner" "$(verdict pushed)"
check "report: ignored file in artifacts/ keeps lane" "keep/artifacts" "$(verdict results)"
check "report: empty artifacts/ does not keep a lane" "reap/owner" "$(verdict empty-dir)"
check "report: plain test output does not keep a lane" "reap/owner" "$(verdict testout)"
check "report: picture in test output and a named folder keep lane" "keep/artifacts" "$(verdict shots)"
check "report: the folders are named" "save-lab wine-tests" "$(column shots 11)"
check "report: traces folder in test output keeps lane" "keep/artifacts" "$(verdict trace)"
check "report: waiting jobd job keeps lane" "keep/jobd" "$(verdict queued)"
check "report: no size for a kept lane" "-" "$(column shots 4)"
check "report: a size for a lane that would go" "1" "$(column clean 4 | grep -cE '^[0-9.]+$')"
check "report: build folders and caches do not keep a lane" "reap/owner" "$(verdict built)"
check "report: .env keeps lane" "keep/ignored" "$(verdict env)"
check "report: .env is named" ".env" "$(column env 11)"
check "report: take keeps lane" "keep/ignored" "$(verdict take)"
check "report: take is named" "data?dir/swing.take" "$(column take 11)"
check "report: log folder keeps lane" "keep/ignored" "$(verdict logs)"
check "report: log folder is named" "src/logs/run.txt" "$(column logs 11)"
check "report: nested repository keeps lane" "keep/ignored" "$(verdict nested)"
check "report: ignored file under a tracked bin/ keeps lane" "keep/ignored" "$(verdict trackedbin)"
check "report: unknown ignored file keeps lane" "keep/ignored" "$(verdict loosebin)"
check "report: registry unchanged" "$registry_before" "$(md5sum <"$W/.grove/registry.json")"
check "report: no lane removed" "22" "$(ls "$W/.scratch" | grep -vc fresh)"
check "report: no notice written" "0" "$(wc -l <"$S/notices.tsv")"
check "report: summary counts" "1" "$(grep -c 'would remove 5 ' <<<"$out")"

touch "$T/job-down"
reports_before=$(md5sum "$S"/report-*.tsv)
run env GROVE_AUTOREAP_MODE=report >/dev/null 2>"$T/silent.err"
check "no answer from the queue: exit 75" "75" "$?"
check "no answer from the queue: says so" "1" "$(grep -c 'jobd did not answer' "$T/silent.err")"
check "no answer from the queue: no new report" "$reports_before" "$(md5sum "$S"/report-*.tsv)"
check "no answer from the queue: nothing removed" "yes" "$([[ -d $(lp clean) ]] && echo yes || echo no)"
rm "$T/job-down"

# jobd answers at the start and then stops answering.
rm -f "$T/job-asked"; touch "$T/job-once"
run env GROVE_AUTOREAP_MODE=report >/dev/null
check "report: queue silent later keeps lane" "keep/jobd-silent" "$(verdict clean)"
rm "$T/job-once"

HOUR=14 run env GROVE_AUTOREAP_MODE=live GROVE_AUTOREAP_NOW=$(( $(date +%s) - 1 )) >/dev/null
check "live by day: nothing removed" "yes" "$([[ -d $(lp clean) ]] && echo yes || echo no)"
check "live by day: the log says why" "5" "$(grep -c 'only between 22:00 and 07:00' "$S/reaped.log")"
rm -f "$S/notices.tsv" "$S/notices.log"

# A file that appears between the scan and the removal keeps the lane: the
# delete lock is held until it is there.
( flock 7; : >"$T/lock-held"; sleep 12; mkdir -p "$(lp empty-dir)/artifacts/late"; echo x >"$(lp empty-dir)/artifacts/late/x.txt" ) 7>"$T/delete.lock" &
pids+=($!)
until [[ -e $T/lock-held ]]; do sleep 0.1; done

now=$(date +%s)
out=$(run env GROVE_AUTOREAP_MODE=live GROVE_AUTOREAP_NOW="$now")
echo "  $out"
check "live: clean lane removed" "no" "$([[ -d $(lp clean) ]] && echo yes || echo no)"
check "live: pushed lane removed" "no" "$([[ -d $(lp pushed) ]] && echo yes || echo no)"
check "live: clean lane deregistered" "null" "$(jq -c '.projects.clean' "$W/.grove/registry.json")"
check "live: fork branch kept (--keep-remote)" "1" "$(git -C "$T/origin.git" branch --list pushed-branch | wc -l)"
check "live: lane with plain test output removed" "no" "$([[ -d $(lp testout) ]] && echo yes || echo no)"
check "live: late file keeps lane" "1" "$(grep -c 'skipped empty-dir: artifacts late at removal time' "$S/reaped.log")"
for t in clean-2 dirty unpushed inuse hb owned frozen fresh results shots trace queued empty-dir env take logs nested loosebin trackedbin; do
  check "live: $t still on disk" "yes" "$([[ -d $(lp "$t") ]] && echo yes || echo no)"
done
check "live: the ignored file is still there" "passed" "$(cat "$(lp results)/artifacts/run 1/result.txt" 2>/dev/null)"
check "live: notice logged for owned" "1" "$(grep -c 'grove lane owned ' "$S/notices.log")"

out=$(run env GROVE_AUTOREAP_MODE=live GROVE_AUTOREAP_NOW=$(( now + 3600 )))
check "live: owned waits inside the grace period" "wait/owner-alive-notified" "$(verdict owned)"
check "live: owned still on disk after 1 h" "yes" "$([[ -d $(lp owned) ]] && echo yes || echo no)"
check "live: no second notice" "1" "$(grep -c 'grove lane owned ' "$S/notices.log")"

out=$(run env GROVE_AUTOREAP_MODE=live GROVE_AUTOREAP_NOW=$(( now + 21 * 3600 )))
echo "  $out"
check "live: owned removed after the grace period" "no" "$([[ -d $(lp owned) ]] && echo yes || echo no)"
check "live: notice entry cleared" "0" "$(grep -c '^owned' "$S/notices.tsv")"
check "live: grove done logged" "1" "$(grep -c 'removed owned' "$S/reaped.log")"

check "bad mode is refused" "2" "$(GROVE_AUTOREAP_MODE=yes "$reap" >/dev/null 2>&1; echo $?)"

exit "$fail"
