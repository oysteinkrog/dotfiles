## Script check in dcg-panel

**Status 2026-12-24: not in use.** The check was rolled back on 2026-12-19 (commit 618d956a),
because it stopped too many normal commands. Until it is back, dcg reads only the command line,
and no list of reviewed scripts is read. The rest of this page describes the check as it was built.

dcg reads only the command line. Before this check, a delete that dcg denied inline ran
unchecked once it was put in a file: `bash /var/tmp/claude/x.sh`, `ssh host 'bash -s' < x.sh`,
`cat x.sh | bash`. dcg-panel now finds every local shell script a Bash command runs, runs dcg
on the script's text, and gives the command the same verdict. A flagged command goes to the
panel with the text of every script it runs.

**If dcg or the panel blocks a command or script, do not edit, replace, wrap, rename or copy it
to get it to run.** Stop and ask manager-security for a hash pin, or ask a person (Oystein,
2026-12-19; the same rule is in `agents/AGENTS.md`, Safety rules).

### How it reads a command

A small lexer splits the command with sh rules: quotes, backslashes, `$(..)`, backticks,
process substitution, heredocs and comments. The parser splits it into simple commands on
`;`, `&&`, `||`, `|`, `&` and newlines, and knows `( )`, `{ }`, `if`, `while`, `until`, `for`,
`select` and `case`. Wrappers are stripped: `env` (with `VAR=x`, options and `-S`), `sudo`,
`doas`, `nohup`, `exec`, `command`, `builtin`, `time`, `nice`, `ionice`, `timeout`, `stdbuf`,
`setsid`, `busybox`, `flock`, `watch`, `su -c`, `systemd-run`, `with-secrets`, `heavy-build`,
`xargs` and `find -exec` (every `-exec` action). Then the command word decides.

### What counts as running a script

- **A shell** (`bash`, `sh`, `zsh`, `dash`, `ksh`, `fish`, by any path): options are parsed
  in order (`--`, `--norc`, `-o`, `-x`, `-e`, `-s`, `-c`, and `-n` or `-o noexec`, which run
  nothing). With `-c TEXT` the text is checked as a command. Otherwise the first operand is
  the script. With no operand, or with `-s`, the shell reads code from stdin.
- **Startup files:** `BASH_ENV`, `ENV`, `$ZDOTDIR/.zshenv`, `--rcfile`, `--init-file`.
- **`source F` and `. F`**, with `--`. A name with no slash is looked up in PATH.
- **A path as the command word** (`./F`, `/abs/F`, `~/dir/F`): checked unless the file is a
  binary or has a known non-shell shebang (python, node, perl, ruby and so on). No shebang,
  and `#!/usr/bin/env -S bash`, count as shell.
- **A bare name** when the command itself changes PATH (`PATH=/x:$PATH name`, `export
  PATH=..`): the name is looked up in the new PATH. A lookup in the PATH folders this user
  can write is built in but off (`CHECK_WRITABLE_PATH`): on the replay it flagged 64, 9, 15
  and 6 of 300 commands, nearly all the machine's own tools (agent-inbox, agent-run, the rm
  shim, aiolos-rc).
- **Stdin to a shell**: `< F` anywhere in the command, `cat F |`, `head F |`, `tail F |`, a
  heredoc, a here-string, `echo TEXT |`, `exec < F` earlier in the same shell, and
  `/dev/stdin`, `/dev/fd/N` or `/proc/self/fd/N` with the matching `N< F`.
- **`ssh host`** with no remote command: stdin is code for the login shell. With a remote
  command, that command is parsed, and stdin fed to a remote shell is code.
- **`eval TEXT`**, with literal text.
- **Commands the check does not model** (`chrt`, `taskset`, `unshare`, `parallel`, `screen`,
  `tmux`, `script` and the like): every argument or stdin file that a shell would run as code
  is checked as a script, and an argument that is shell text (`tmux new "bash F"`) is
  searched for scripts. Only a short list is skipped, because those commands never run a
  file: `cat`, `less`, `more`, `head`, `tail`, `grep`, `rg`, `wc`, `diff`, `cmp`,
  `sha256sum`, `md5sum`, `file`, `stat`, `ls` (read a file), `sed` (reads its input as
  text), `cp`, `mv`, `scp`, `rsync` (copy it), `chmod` (change its mode), `echo`, `printf`, `test`, `[` (take text), `read`, `mapfile` (read lines
  into variables), and `git add`, `diff`, `show`, `log`, `status`, `blame`.
- A shell or `ssh` among an unknown command's words (`chrt 0 bash F.py`, `unshare -r ssh host
  < F`), or inside a command-string argument (`tmux new "bash F.py"`): the words from there on
  are checked as a command, so a shell operand is a script whatever its extension. The
  data-extension rule applies only to files passed as plain arguments, and only to files
  with no x bit: an executable file with no shebang runs as sh under execvp
  (`chrt -o 0 F.py`), so it counts as a script whatever its name.
- `"$@"` in `sh -c` text, and the input of `xargs` or `find -exec` given to a shell, count as
  possible scripts.

Scripts are checked 3 levels of files deep. Each level counts `bash F`, `source F`, `. F`,
`./F` and stdin files. A script is checked again when it runs from a different folder or
with a different stdin.

### Deny rules

The command is denied (and goes to the panel) when any of these holds:

1. dcg flags the text of a script the command runs, or shell code inside the command
   (`bash -c`, `ssh` remote text, a heredoc fed to a shell).
2. A script path cannot be named exactly: a variable not set by one literal assignment
   earlier in the same shell, a command substitution, a glob, brace expansion
   (`D/{e,f}.sh`), a relative path after a `cd` that may not run or may fail, or a command
   word that is a variable.
   A command not on the skip list that gets file names the check cannot name also counts:
   a glob argument (`chrt -o 0 D/a*.py`), names from xargs input (`ls F | xargs chrt -o 0`,
   `echo F | xargs -n1 env`), or `find -exec CMD {}`, including a command word that is
   `{}` or the xargs `-I` replacement (`find D -exec {} \;`, `xargs -I{} {}`).
3. A script path does not exist, is not a regular file, or cannot be read.
4. A shell reads code from a source the check cannot read: `curl | bash`, `bash <(..)`,
   `printf | bash`, a pipe from any other command, or `/dev/fd/N` with no matching redirect.
5. A command changes or names a script and also runs it in the same call (write-and-run).
   This holds across script levels: `cp a b; bash wrapper.sh` where wrapper.sh runs b.
6. Scripts nest more than 3 levels of files deep.
7. A script is over 256 KiB or has binary data in it.
8. `at`, `batch` or `crontab` read a file or stdin (they run code later). `at -l` and
   `crontab -l`, `-r`, `-e` are fine.
9. `eval` of text the check cannot see.
10. dcg fails on a script's text.
11. The check itself fails on the command.

There is no exemption for committed scripts. The machine's own tools run by path go to the
panel when dcg flags their text.

After a panel "no", the deny text tells the agent not to run the same change in another
form and to ask Oystein with the question tool.

### Known residuals

- Scripts on the remote side of `ssh` (`ssh host bash /opt/x.sh`) are not read (LOW).
- A shell script with no shebang and without the x bit, renamed to a data extension (`.py`,
  `.md`, `.json`, `.html` and so on; `.txt` still counts as a script), and handed to a command
  the check does not model is taken as data. A file with any x bit and no shebang counts as a
  script whatever its extension.
- Other languages: `python -c`, `perl -e`, `node -e`, `awk` with `system()`, `vim -c '!..'`.
- Code run through tool settings: `git -c core.pager=..`, `git -c alias.x='!..'` (both make
  `git` leave the skip list, but the code in them is not parsed), `GIT_SSH_COMMAND`,
  `rsync -e`, `scp -S`, `ssh -o ProxyCommand`, and a sed script with `e` or `s///e`.
- A script put in a PATH folder (`~/bin`, `~/.local/bin`, or with `sudo` in `/usr/local/bin`)
  in one call and run by bare name in a later call is not read (MEDIUM). The deny text tells
  agents that doing this to get past a verdict counts as running it inline.
- A command not on the skip list that gets a file name from a command substitution or a
  variable (`chrt -o 0 $(ls F)`, `f=$(..); chrt -o 0 "$f"`) is not read (MEDIUM). Failing
  closed on every unresolved argument would also flag `curl "$URL"` and `docker run $IMG`.
  The deny text rule about other forms covers it.

### Tests

`test_script_check.py` builds its fixtures in a temp folder and runs each command through the
hook with the panel stubbed. `--dcg-stub` replaces dcg with a stub that denies any text with
`rm -rf` in it; the stub is also used when dcg is missing. `replay_session.py TRANSCRIPT N`
runs the last N Bash commands of a Claude transcript through the check and lists the flags.
