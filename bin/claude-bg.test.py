"""Tests for claude-bg: which background commands of a Claude session only wait or read.
They use script text and fake process entries only, and start or stop no process.

Run: python3 ~/.dotfiles/bin/claude-bg.test.py
"""

import importlib.machinery
import importlib.util
import json
import os
import shutil
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any

_path = str(Path(__file__).with_name("claude-bg"))
_loader = importlib.machinery.SourceFileLoader("claude_bg", _path)
_spec = importlib.util.spec_from_loader("claude_bg", _loader)
assert _spec is not None
cb: Any = importlib.util.module_from_spec(_spec)
_loader.exec_module(cb)

WAITERS = [
    # Oystein's 2026-12-14 case: wait loops on a jobd .exit file, finished git log -S searches.
    "J=1797-2012362-2958ba12; L=~/.local/state/jobd/logs; until [ -f $L/$J.exit ]; do sleep 5; done; "
    'cat $L/$J.exit; grep -E "pass|fail" $L/$J.log | cut -c1-1500 | head',
    'f=/home/x/.local/state/jobd/logs/1.exit; until [ -s "$f" ]; do sleep 10; done; echo "exit $(cat $f)"',
    "timeout 600 bash -c 'while [ ! -f /x/1.exit ]; do sleep 30; done'",
    "job wait 1797243088409869395-2365005-415ff562 2>&1 | tail -25",
    "job status 1797 --json | jq -r .state",
    "until job status abc | grep -q done; do sleep 60; done",
    "git log -S 'freeze_force' --all --oneline | head -20",
    "cd ~/work/desktop && git -C sub log -S foo -- src/ | head",
    "rg -n 'background_work' ~/projects | head -5",
    "find ~/work -name '*.jsonl' -mmin -5 2>/dev/null | wc -l",
    "tail -f /var/tmp/claude/x.log",
    "until [ $(pgrep -fc 'cass search') -le 0 ]; do sleep 3; done",
    "while ! test -f /x/done; do sleep 30; done; date '+%H:%M'",
    "x=$(cat /x/id); until [ -f /x/$x.exit ]; do sleep 5; done",
    "gh run watch 123 --exit-status",
    'until s=$(gh api repos/o/r/commits/$sha/check-runs --paginate --jq .x); [ -n "$s" ]; do sleep 60; done',
    "sleep 600",
    "sed -n 44,48p tpg.md | cut -c1-400; sed -n 119,121p >/dev/null",
    "cat <<'EOF'\ncargo build\nEOF",
    'case "$s" in COMPLETED*|FAILED*) echo "$s"; break;; *) sleep 60;; esac',
    "ids=(a b c); for id in ${ids[@]}; do until [ -f $L/$id.exit ]; do sleep 5; done; done",
    "L=/x; for i in $(seq 1 700); do for id in $ids; do if [ -f $L/$id.exit ]; then "
    'echo "$id $(head -c 300 $L/$id.log | grep -o \'cargo test[^"]*\' | head -1)"; '
    "grep '^test result' $L/$id.log | awk '{p+=$4} END {print p}'; fi; done; sleep 5; done",
    "# wait for the job\nuntil [ -f /x.exit ]; do sleep 5; done  # then report",
]
REAL = [
    "heavy-build cargo test -p fullswing-kit",
    "sleep 600; cargo build",
    "until [ -f x ]; do sleep 5; done; python3 train.py",
    "until ! ssh -n vega 'squeue -h -j 3520' | grep -q .; do sleep 120; done",
    "bash /var/tmp/claude/sd-render/run.sh",
    "sed -i 's/a/b/' file",
    "find . -name '*.tmp' -delete",
    "find . -exec rm {} +",
    "git commit -m x -- file",
    "git push origin HEAD",
    "job submit --detach -- cargo build",
    'echo "$(rm -rf /x)"',
    "$CMD --flag",
    "rg -l foo | xargs sed -i s/a/b/",
    "bash <<EOF\ncargo build\nEOF",
    'case "$s" in done) cargo build;; esac',
    "until [ -f x ]; do sleep 5; done # comment ; cargo build\nmake",
    "/var/tmp/claude/wait.sh",
    "npm test",
    "gh api -X POST repos/o/r/issues -f title=x",
]


class ScriptTests(unittest.TestCase):
    def test_waiters(self):
        for s in WAITERS:
            with self.subTest(s=s):
                ok, why = cb.script_ok(s)
                self.assertTrue(ok, why)

    def test_real_work(self):
        for s in REAL:
            with self.subTest(s=s):
                ok, _ = cb.script_ok(s)
                self.assertFalse(ok)

    def test_tool_script(self):
        argv = [
            "/usr/bin/zsh",
            "-c",
            "source /home/x/.claude/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null || true && "
            'eval \'f=/x/1.exit; until [ -s "$f" ]; do sleep 10; done; echo "exit $(cat $f)"\' '
            "< /dev/null && pwd -P >| /var/tmp/claude/claude-cd21-cwd",
        ]
        self.assertEqual(
            cb.tool_script(argv),
            'f=/x/1.exit; until [ -s "$f" ]; do sleep 10; done; echo "exit $(cat $f)"',
        )
        argv2 = [
            "/usr/bin/zsh",
            "-c",
            "source s && eval 'grep -q '\"'\"'a b'\"'\"' f' < /dev/null && pwd -P >| c",
        ]
        self.assertEqual(cb.tool_script(argv2), "grep -q 'a b' f")


def P(argv, ppid=1, comm=None):
    return {
        "ppid": ppid,
        "start": "1",
        "argv": argv,
        "comm": comm or os.path.basename(argv[0]),
    }


SNAP = "source /h/.claude/shell-snapshots/snapshot-zsh-1.sh && eval '{}' < /dev/null && pwd -P >| c"


class ChildTests(unittest.TestCase):
    def run_child(self, procs):
        kids = cb.children(procs)
        return cb.classify_child(procs, kids, 10, set())

    def test_wait_loop_with_sleep(self):
        sh = [
            "/usr/bin/zsh",
            "-c",
            SNAP.format("until [ -f /x/1.exit ]; do sleep 5; done"),
        ]
        ok, item = self.run_child({10: P(sh, 9, "zsh"), 11: P(["sleep", "5"], 10)})
        self.assertTrue(ok, item)

    def test_real_child_process(self):
        # The script looks harmless but a build runs under it: real work.
        sh = ["/usr/bin/zsh", "-c", SNAP.format("sleep 1")]
        ok, item = self.run_child({10: P(sh, 9, "zsh"), 11: P(["cargo", "build"], 10)})
        self.assertFalse(ok)
        self.assertIn("cargo", item["why"])

    def test_job_status_under_python(self):
        sh = ["/usr/bin/zsh", "-c", SNAP.format("job wait 1 | tail")]
        ok, _ = self.run_child(
            {
                10: P(sh, 9, "zsh"),
                11: P(["python3", "/h/bin/job", "wait", "1"], 10),
                12: P(["tail"], 10),
            }
        )
        self.assertTrue(ok)

    def test_job_wake_hook(self):
        h = ["bash", "/h/.claude/hooks/job-wake.sh"]
        ok, _ = self.run_child(
            {
                10: P(h, 9, "bash"),
                11: P(["python3", "/h/.claude/hooks/job-wake.py"], 10),
            }
        )
        self.assertTrue(ok)

    def test_other_hook_is_real(self):
        ok, _ = self.run_child(
            {10: P(["bash", "/h/.claude/hooks/other.sh"], 9, "bash")}
        )
        self.assertFalse(ok)

    def test_mcp_server_ignored(self):
        self.assertIsNone(
            self.run_child({10: P(["node", "/x/mcp-server.js"], 9, "node")})
        )

    def test_unreadable_idle_shell(self):
        ok, _ = self.run_child(
            {
                10: P(
                    [
                        "/usr/bin/zsh",
                        "-c",
                        "source /h/.claude/shell-snapshots/snapshot-zsh-1.sh",
                    ],
                    9,
                    "zsh",
                )
            }
        )
        self.assertTrue(ok)


class SubagentTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="claude-bg-test-", dir="/var/tmp")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        cb.PROJECTS = self.tmp
        os.makedirs(f"{self.tmp}/p/S/subagents")
        open(f"{self.tmp}/p/S.jsonl", "w").close()

    def agent(self, name, tools, finished=False, age=0):
        d = f"{self.tmp}/p/S/subagents"
        json.dump(
            {"description": name, "finished": finished},
            open(f"{d}/agent-{name}.meta.json", "w"),
        )
        content = [{"type": "text", "text": "x"}] + [
            {"type": "tool_use", "name": n, "input": i} for n, i in tools
        ]
        with open(f"{d}/agent-{name}.jsonl", "w") as f:
            f.write(
                json.dumps(
                    {"type": "assistant", "message": {"id": "m1", "content": content}}
                )
                + "\n"
            )
        if age:
            t = time.time() - age
            os.utime(f"{d}/agent-{name}.jsonl", (t, t))

    def test_classes(self):
        self.agent("ended", [])
        self.agent(
            "waits", [("Bash", {"command": "until [ -f /x.exit ]; do sleep 600; done"})]
        )
        self.agent("edits", [("Edit", {"file_path": "x"})])
        self.agent("builds", [("Bash", {"command": "cargo build"})])
        self.agent("old", [("Edit", {})], age=3600)
        self.agent("done", [("Edit", {})], finished=True)
        got = {i["cmd"]: ok for ok, i in cb.subagent_items("S")}
        self.assertEqual(
            got, {"ended": True, "waits": True, "edits": False, "builds": False}
        )


if __name__ == "__main__":
    unittest.main()
