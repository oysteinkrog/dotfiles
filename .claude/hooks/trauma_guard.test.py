#!/usr/bin/env python3
"""Tests for trauma_guard.py. Run: python3 trauma_guard.test.py

Only the check function is called, on text. No example command runs. The rules here are made
up, so the test does not read ~/.cass-memory.
"""

import importlib.util
import sys
import time
from pathlib import Path

SRC = Path(__file__).with_name("trauma_guard.py")
spec = importlib.util.spec_from_file_location("trauma_guard", SRC)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

FLAG = "--no-" + "verify"
RULE = {"id": "t1", "status": "active", "pattern": "git commit.*" + FLAG}
BAD_RULE = {"id": "t2", "status": "active", "pattern": "(unclosed"}

B, OK = True, False

# (command, should_block)
cases = [
    # --- the rule itself ---
    (f"git commit {FLAG} -m x", B),
    (f'git commit -m "fix: a" {FLAG}', B),
    (f"cd /x && git commit -m x {FLAG} -- a.py", B),
    (f"GIT COMMIT -m x {FLAG}", B),
    # --- inside a nested shell: must stay blocked ---
    (f"bash -c 'git commit -m x {FLAG}'", B),
    (f'bash -lc "cd /x && git commit {FLAG}"', B),
    (f"ssh somewhere 'git commit {FLAG}'", B),
    (f"eval 'git commit {FLAG}'", B),
    (f"bash <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"ssh somewhere <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"echo 'git commit {FLAG}' | bash", B),
    (f"echo 'git commit {FLAG}' | ssh somewhere", B),
    (f"echo 'git commit {FLAG}' | sudo /bin/sh -s", B),
    # --- a # inside a word is no comment, and a quoted flag is a flag ---
    (f"git commit -m fix#12 {FLAG}", B),
    (f"git commit -m x '{FLAG}'", B),
    # --- text that cannot be parsed counts as a whole ---
    (f"git commit -m 'open {FLAG}", B),
    # --- what looks like a heredoc hides nothing ---
    (f"# see <<EOF\ngit commit {FLAG}", B),
    (f"ls # see <<EOF\ngit commit {FLAG}", B),
    (f"echo $((1<<X))\ngit commit {FLAG}", B),
    (f"cat <<< EOF\ngit commit {FLAG}", B),
    (f"echo '<<EOF'\ngit commit {FLAG}", B),
    (f"cat <<'END-1'\nx\nEND-1\ngit commit {FLAG}", B),
    (f"cat <<'E F'\nx\nE F\ngit commit {FLAG}", B),
    (f"cat > n.md <<'END-1'\nx\nEND-1\ngit commit {FLAG}", B),
    (f"cat > n.md <<'E F'\nx\nE F\ngit commit {FLAG}", B),
    (f"cat > n.md <<'EOF'\nx\n EOF\nEOF\ngit commit {FLAG}", B),
    (f"cat > n.md <<-'EOF'\n\tx\n\tEOF\ngit commit {FLAG}", B),
    # --- text that the shell runs ---
    (f'echo "$(git commit {FLAG})"', B),
    (f'echo "`git commit {FLAG}`"', B),
    (f'git commit -m "$(git commit {FLAG})"', B),
    (f'git commit -m "`git commit {FLAG}`"', B),
    (f"cat <<EOF\n$(git commit {FLAG})\nEOF", B),
    (f"cat > n.md <<EOF\n$(git commit {FLAG})\nEOF", B),
    (f"cat > n.md <<'EOF'\n$(git commit {FLAG})\nEOF", B),
    (f"echo $'\\''; git commit {FLAG}; echo '", B),
    (f"source /dev/stdin <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f". /dev/stdin <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"source <(echo 'git commit {FLAG}')", B),
    (f"env -S 'git commit {FLAG}'", B),
    (f"watch 'git commit {FLAG}'", B),
    (f"tmux new 'git commit {FLAG}'", B),
    (f"parallel ::: 'git commit {FLAG}'", B),
    (f"trap 'git commit {FLAG}' EXIT", B),
    (f"su -c 'git commit {FLAG}'", B),
    (f"git -c alias.x='!git commit {FLAG}' x", B),
    (f"python3 -c 'import os; os.system(\"git commit {FLAG}\")'", B),
    (f"fish --command 'git commit {FLAG}'", B),
    (f"S=bash; $S -c 'git commit {FLAG}'", B),
    # --- a message or note that something else could run, or that is no message ---
    (f"cat > n <<'EOF'\ngit commit {FLAG}\nEOF\nbash n", B),
    (f"cat > n <<'EOF'\ngit commit {FLAG}\nEOF\n./n", B),
    (f"cat > /dev/stdout <<'EOF' | bash\ngit commit {FLAG}\nEOF", B),
    (f"cat > .git/hooks/x <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > a > b <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > \"$F\" <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"git commit -m 'git commit {FLAG}'; git log -1 --format=%B | sh", B),
    (f"git commit -F -m '{FLAG}'", B),
    (f"git commit --author -m '{FLAG}'", B),
    (f"git commit -m $X '{FLAG}'", B),
    (f"git commit -m x -- a.md # {FLAG}", B),
    (f"git commit -m 'a' {FLAG} -m 'b'", B),
    (f"git commit -m x \\\n{FLAG}\ngit commit {FLAG}", B),
    # --- too long to look at in parts: the whole text ---
    (f"git commit -m 'why {FLAG} is bad' -- a.md\n" + "ls\n" * 7000, B),
    # --- a search or an echo with the flag stays stopped ---
    (f"rg 'git commit.*{FLAG}' docs", B),
    (f'echo "never use git commit {FLAG}"', B),
    # --- other commands ---
    ("git commit -m x -- a.py", OK),
    (f"git push {FLAG}", OK),
    ("ls -la", OK),
    # --- found by reading, 2026-12-25: text about the flag was read as the flag ---
    (f'git commit -m "docs: say why {FLAG} is not allowed" -- a.md', OK),
    (f"git commit -F - <<'EOF'\ndocs: hooks\n\nThe scan prints git commit {FLAG}.\nEOF", OK),
    (f"git add a.md && git commit -m 'docs: why git commit {FLAG} is bad' && git push", OK),
    (f"git -C /x commit --message='why git commit {FLAG} is bad' -- a.md", OK),
    (f"cat > n.md <<'EOF'\nNever use git commit {FLAG}.\nEOF", OK),
    (f"cat > n.txt <<'EOF'\nNever use git commit {FLAG}.\nEOF", OK),
    (f"cat > 'my notes.md' <<'EOF'\nNever use git commit {FLAG}.\nEOF", OK),
    # --- only .md and .txt are notes: the text of any other file can run later ---
    (f"cat > a.sh <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > a.py <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > ~/.bashrc <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > /etc/cron.d/x <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > 'a.md'.sh <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > 'a.md ' <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > a.MD <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > a.md.x <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > amd <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > \"$F.md\" <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat > a.md/../a.sh <<'EOF'\ngit commit {FLAG}\nEOF", B),
    (f"cat <<'END-1' > n.md\nit's git commit {FLAG}\nEND-1\ngit commit -F n.md", OK),
]

# Slow in an earlier draft. The hook must answer long before Claude Code gives up on it.
SECONDS = 2
slow = [
    ("500 bash -c", "bash -c 'ls'\n" * 500),
    ("3,000 bash -c", "bash -c 'ls'\n" * 3000),
    ("5,000 open braces", "${" * 5000),
    ("5,000 open quotes", "\"'" * 5000),
    ("19,000 characters of commits", "git commit -m 'x' -- a\n" * 850),
]


def main():
    fails = 0
    for command, want in cases:
        got = guard.check_command(command, [BAD_RULE, RULE]) is not None
        if got != want:
            fails += 1
            print(f"FAIL block={got} want={want}  {command!r}")
    if guard.check_command(f"git commit {FLAG}", []) is not None:
        fails += 1
        print("FAIL blocked without a rule")
    # The block text must not tell an agent to switch the rule off.
    if "trauma heal" in SRC.read_text():
        fails += 1
        print("FAIL the block text still says how to switch the rule off")
    for name, command in slow:
        # The rule must match, or the hook has nothing to look at.
        start = time.monotonic()
        blocked = guard.check_command(f"{command}\ngit commit {FLAG}", [RULE]) is not None
        took = time.monotonic() - start
        print(f"{name}: {took:.2f} s")
        if took > SECONDS or not blocked:
            fails += 1
            print(f"FAIL {name}: {took:.2f} s, block={blocked}")
    total = len(cases) + len(slow) + 2
    print(f"{total - fails}/{total} correct")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
