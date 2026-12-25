#!/usr/bin/env python3
"""Detect a raw `git worktree add` / `git clone` / `gh repo clone` invocation
whose TARGET directory resolves under a grove-managed work_dir, plus two
grove invocations agents must not run: `grove list` (a per-project git status
scan that takes 17+ minutes on WSL1) and `grove done --force`.

Reads the candidate shell command from GROVE_GUARD_COMMAND, the PreToolUse
payload's cwd from GROVE_GUARD_CWD, and newline-separated guarded work_dirs
from GROVE_GUARD_WORKDIRS. When the command should be denied, prints one line
`KIND<TAB>DETAIL` and exits 0, where KIND is `worktree` (DETAIL = resolved or
indeterminate target), `grove_list` or `grove_done_force` (DETAIL = the
offending command segment). Prints nothing when it is fine.

Kept in its own file rather than inlined into the hook script, matching
rg-replace-detect.py's split: this needs real shell tokenization (quoting,
`git -C`, URL-derived clone dirs, heredocs), and that logic is easier to get
right and test in Python than in bash.
"""

import os
import re
import shlex
import sys

HEREDOC_RE = re.compile(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?")

# && || | ; $( ` and newline all start a new shell command. Splitting on
# these (found in the QUOTE-BLANKED text, never the raw text) is what lets a
# quoted mention of "git worktree add" inside some other command's argument
# -- e.g. a `br update --description` documenting this very hook -- end up
# tokenized as part of that other command's single argument instead of being
# mistaken for a real invocation.
SEPARATOR_RE = re.compile(r"&&|\|\||\||;|\$\(|`|\n")

WRAPPERS = {"time", "command", "env", "nice", "nohup"}
ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
HOME_RE = re.compile(r"^(?:~|\$HOME|\$\{HOME\})(?=/|$)")


def quote_end(text, i):
    """The position of the quote that closes the one at I, or the end of TEXT."""
    j = i + 1
    while j < len(text):
        if text[j] == "\\" and text[i] == '"':
            j += 2
            continue
        if text[j] == text[i]:
            break
        j += 1
    return j


def brace_end(text, i):
    """The position after the } that closes the ${ at I, or None when it stays open."""
    depth = 0
    while i < len(text):
        ch = text[i]
        if ch == "\\":
            i += 2
            continue
        if ch in "\"'":
            i = quote_end(text, i) + 1
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return None


def blank_comments(text):
    """Replace shell comments with spaces, preserving length and position.

    The one place that knows what a comment is. As in the shell, a # opens one
    only at the start of a word: not in `fix#12`, `$#`, `${x#y}`, `$(cmd)#x`,
    after an escaped space, or in quotes.
    """
    out = list(text)
    i = 0
    n = len(text)
    word_start = True
    parens = []  # for each open (, True when it belongs to a $( ) or <( ) inside a word
    while i < n:
        ch = text[i]
        if ch == "\\":
            if text[i + 1 : i + 2] != "\n":  # an escaped line break only joins two lines
                word_start = False
            i += 2
            continue
        if ch in "\"'":
            i = quote_end(text, i) + 1
            word_start = False
            continue
        if text.startswith("${", i):
            end = brace_end(text, i)
            if end is None:
                break  # broken text: what follows is not known to be a comment
            i = end
            word_start = False
            continue
        if ch == "#" and word_start:
            while i < n and text[i] != "\n":
                out[i] = " "
                i += 1
            continue
        if ch == "(":
            parens.append(text[i - 1 : i] in ("$", "<", ">"))
        if ch == ")":
            # With no ( in TEXT it is not known which kind it closes: no comment then.
            word_start = not parens.pop() if parens else False
        else:
            word_start = ch in " \t\n;&|("
        i += 1
    return "".join(out)


def split_words(text):
    """`shlex.split` for shell text: comments are dropped, a # inside a word is
    kept. Use this instead of `shlex.split(text, comments=True)`, which cuts
    `fix#12 DIR` to `fix`. Text with an open quote or a last backslash after
    the # is cut there all the same. Raises ValueError when that fails too.
    """
    try:
        return shlex.split(blank_comments(text))
    except ValueError:
        return shlex.split(text, comments=True)


def blank_quotes(text):
    """Replace comments and quoted spans with spaces, preserving length and
    position. An apostrophe in a comment opens no quote, and a ; in it ends no
    command."""
    text = blank_comments(text)
    out = list(text)
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "\\":
            i += 2
            continue
        if ch in "\"'":
            j = quote_end(text, i)
            for k in range(i, min(j + 1, n)):
                out[k] = " "
            i = j + 1
            continue
        i += 1
    return "".join(out)


def blank_data_regions(text):
    """Blank heredoc bodies and quoted spans, keeping length/position so the
    result can be used only to locate segment boundaries -- the ORIGINAL
    text at those same boundaries is what gets tokenized, so real quoting
    (a clone URL, a worktree path) survives intact.
    """
    lines = text.split("\n")
    body = [False] * len(lines)

    pending = None
    for idx, line in enumerate(lines):
        if pending is not None:
            if line.strip() == pending:
                pending = None
            else:
                body[idx] = True
            continue
        # Comments first: `# see <<EOF` starts no heredoc.
        m = HEREDOC_RE.search(blank_comments(line)) if "<<" in line else None
        if m:
            pending = m.group(1)

    without_bodies = "\n".join(
        " " * len(line) if body[idx] else line for idx, line in enumerate(lines)
    )
    return blank_quotes(without_bodies)


def split_segments(original, blanked):
    """Split ORIGINAL text at the separator positions found in BLANKED text.
    A segment that is blank in BLANKED is data, not a command: a heredoc body
    line or a line inside a multi-line quote. It is dropped, so `cat <<EOF`
    followed by a line that reads like a command never counts as running it.
    """
    segments = []
    pos = 0
    for m in SEPARATOR_RE.finditer(blanked):
        if blanked[pos : m.start()].strip():
            segments.append(original[pos : m.start()])
        pos = m.end()
    if blanked[pos:].strip():
        segments.append(original[pos:])
    return segments


SHELLS = {"sh", "bash", "zsh", "dash", "ksh", "fish"}


def nested_command(segment):
    """The text that one simple command hands to another shell on this machine
    (`sh -c TEXT` or `eval TEXT`), or None. Raises ValueError on an open quote.
    """
    tokens = split_words(segment)
    for i, token in enumerate(tokens):
        name = os.path.basename(token.lstrip("({"))
        if name == "eval":
            return " ".join(tokens[i + 1 :])
        if name in SHELLS:
            rest = tokens[i + 1 :]
            for j, arg in enumerate(rest):
                if arg.startswith("-") and not arg.startswith("--") and "c" in arg:
                    return next((a for a in rest[j + 1 :] if not a.startswith("-")), None)
            return None
    return None


# --- text that is surely data -------------------------------------------------
#
# trauma_guard.py and wine-prefix-detect.py judge the whole text of a command.
# without_data takes out only a commit message, and a note written with
# `cat > FILE`. It reads a small part of the shell language. Anything else in
# the command, and it takes out nothing.

DATA_SIZE_MAX = 20_000
# A command that has any other program in it is judged whole, because that
# program could run the text: a shell, ssh, xargs, a script, `$S -c`.
DATA_HEADS = {
    "git", "cat", "cd", "echo", "printf", "ls", "mkdir", "pwd", "true", "head",
    "tail", "wc", "date", "sha256sum",
}  # fmt: skip
BARE_RE = re.compile(r"[A-Za-z0-9_@%+=:,./~^-]+|\$[A-Za-z_][A-Za-z0-9_]*")
SINGLE_RE = re.compile(r"'([^']*)'")
DOUBLE_RE = re.compile(r'"((?:[^"\\]|\\.)*)"', re.S)
# The end word must be quoted as a whole, so the shell takes the body as it is.
DATA_HEREDOC_RE = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]+)'|\"([^\"\\$`\n]+)\")(?=[ \t\n;&|>]|$)")
DATA_REDIRECT_RE = re.compile(r"&>>?|\d?>&\d|\d?>>?|\d?<")
# Files that git itself could run: hooks and its own config.
RUN_BY_GIT_RE = re.compile(r"\.git|hook")
# Only these options of `git commit` are known not to take the next word.
COMMIT_FLAGS = {
    "-a", "--all", "-s", "--signoff", "-q", "--quiet", "-v", "--verbose", "-n",
    "--no-" "verify", "--amend", "--no-edit", "--allow-empty", "--dry-run",
}  # fmt: skip


class NotSure(Exception):
    """The text has something that without_data does not know."""


def without_data(command):
    """COMMAND with the text that is surely data replaced by spaces, else
    COMMAND itself. Data is only:

      - the value of -m or --message of `git commit`, in quotes
      - a heredoc body with a quoted end word, for `git commit -F -` or
        `cat > FILE`, where the name of FILE ends in .md or .txt

    and never text with `$(` or a backtick.
    """
    if len(command) > DATA_SIZE_MAX:
        return command
    try:
        spans = data_spans(command)
    except Exception:  # NotSure, or a bug here: judge everything
        return command
    out = list(command)
    for start, end in spans:
        for k in range(start, end):
            if out[k] != "\n":
                out[k] = " "
    return "".join(out)


def data_spans(text):
    """The (start, end) of each data text. Raises NotSure."""
    spans = []
    simple = []  # the words of the current command: (text, span inside one pair of quotes)
    files = []  # its redirects to and from a file: (operator, target)
    own = False  # the current command has a heredoc
    heredoc = None  # (strips tabs, end word) of the heredoc whose body comes next
    i = 0
    n = len(text)

    def end_command():
        nonlocal simple, files, own
        if simple or files or own:
            spans.extend(command_data(simple, files, own))
        simple, files, own = [], [], False

    while i < n:
        ch = text[i]
        if ch in " \t":
            i += 1
        elif ch == "\n":
            end_command()
            i += 1
            if heredoc is not None:
                body, i = heredoc_body(text, i, *heredoc)
                spans.append(body)
                heredoc = None
        elif ch == "\\" and text[i + 1 : i + 2] == "\n" and heredoc is None:
            i += 2
            if i < n and text[i] not in " \t\n":
                raise NotSure  # the line break may be inside a word
        elif ch == "#":
            stop = text.find("\n", i)
            stop = n if stop < 0 else stop
            # Plain words only, so it does not matter if this is a comment or not.
            if heredoc is not None or re.search(r"[^\w .,:;!?/+=-]", text[i + 1 : stop]):
                raise NotSure
            i = stop
        elif m := DATA_HEREDOC_RE.match(text, i):
            if heredoc is not None:
                raise NotSure
            heredoc = (m.group(1) == "-", m.group(2) or m.group(3))
            own = True
            i = m.end()
        elif text.startswith("<<", i):
            raise NotSure
        elif m := DATA_REDIRECT_RE.match(text, i):
            op = m.group(0)
            i = m.end()
            if re.fullmatch(r"\d?>&\d", op):
                if text[i : i + 1] not in ("", " ", "\t", "\n", ";", "|", "&"):
                    raise NotSure
                continue
            while text[i : i + 1] in (" ", "\t"):
                i += 1
            word, _, i = data_word(text, i, heredoc is not None)
            files.append((op, word))
        elif ch in ";|&":
            end_command()
            i += 1
        else:
            word, span, i = data_word(text, i, heredoc is not None)
            simple.append((word, span))
    end_command()
    if heredoc is not None:
        raise NotSure  # no body
    return spans


def data_word(text, i, one_line):
    """One word from position I: (text, span or None, position after it). SPAN
    is the inside of the last quoted part, when the word ends with it."""
    value = ""
    span = None
    start = i
    while i < len(text) and text[i] not in " \t\n;|&<>":
        if text[i] == "#" and i > start:
            value += "#"
            span = None
            i += 1
            continue
        if m := BARE_RE.match(text, i):
            value += m.group(0)
            span = None
        elif m := SINGLE_RE.match(text, i) or DOUBLE_RE.match(text, i):
            inside = m.group(1)
            if "$(" in inside or "`" in inside or (one_line and "\n" in inside):
                raise NotSure
            value += inside
            span = (m.start(1), m.end(1))
        else:
            raise NotSure
        i = m.end()
    if i == start:
        raise NotSure
    return value, span, i


def heredoc_body(text, i, strip_tabs, end_word):
    """((start, end) of the body, position of the end word's line end). Only a
    line that is exactly the end word ends it, as in the shell."""
    start = i
    while i <= len(text):
        stop = text.find("\n", i)
        stop = len(text) if stop < 0 else stop
        line = text[i:stop]
        if (line.lstrip("\t") if strip_tabs else line) == end_word:
            if "$(" in text[start:i] or "`" in text[start:i]:
                raise NotSure
            return (start, i), stop
        i = stop + 1
    raise NotSure


def command_data(simple, files, has_heredoc):
    """The data spans in the words of one command. Raises NotSure for a command
    that could run a text, and for a heredoc that is no data.
    """
    words = [w for w, _ in simple]
    if not words or words[0] not in DATA_HEADS:
        raise NotSure
    if words[0] == "cd" and any(RUN_BY_GIT_RE.search(w) for w in words):
        raise NotSure
    if words[0] == "cat" and has_heredoc:
        # Exactly `cat > FILE <<'END'`, and FILE is a note: its name, without the
        # quotes, ends in .md or .txt. The text of any other file can run later.
        if len(words) > 1 or [op for op, _ in files] != [">"]:
            raise NotSure
        name = files[0][1]
        if not re.search(r"\w\.(?:md|txt)\Z", name):
            raise NotSure
        if not re.fullmatch(r"[\w./~ -]+", name) or RUN_BY_GIT_RE.search(name):
            raise NotSure
        if re.match(r"/+(dev|proc)\b", name):
            raise NotSure
        return []
    i = 1
    while words[0] == "git" and words[i : i + 1] == ["-C"]:
        if any("$" in w and not whole_quote(w, s) for w, s in simple[i + 1 : i + 2]):
            raise NotSure
        i += 2
    if words[0] != "git" or words[i : i + 1] != ["commit"]:
        if has_heredoc:
            raise NotSure
        return []
    spans = []
    from_input = False
    i += 1
    while i < len(simple) and words[i] != "--":
        word, span = simple[i]
        if word in ("-m", "--message", "-F", "--file"):
            if i + 1 == len(simple):
                raise NotSure
            value, inside = simple[i + 1]
            quoted = whole_quote(value, inside)
            if "$" in value and not quoted:
                raise NotSure  # it may become more than one word
            if word in ("-F", "--file"):
                from_input = value == "-"
            elif quoted:
                spans.append(inside)
            i += 2
            continue
        if word.startswith("--message="):
            if whole_quote(word[len("--message=") :], span):
                spans.append(span)
        elif word.startswith("-"):
            if word not in COMMIT_FLAGS:
                raise NotSure  # it may take the next word
        elif "$" in word:
            raise NotSure
        i += 1
    if has_heredoc and (not from_input or any(op.endswith("<") for op, _ in files)):
        raise NotSure
    return spans


def whole_quote(value, span):
    """True when VALUE is one quoted text and nothing else."""
    return span is not None and span[1] - span[0] == len(value)


def strip_wrappers(tokens):
    i = 0
    while i < len(tokens):
        t = tokens[i]
        if ENV_ASSIGN_RE.match(t) or t in WRAPPERS:
            i += 1
            continue
        break
    return tokens[i:]


def resolve_dir(value, base):
    """Resolve VALUE against BASE. Absolute values ignore BASE. Returns None
    when VALUE is relative and BASE is unknown (indeterminate).
    """
    if not value:
        return base
    if os.path.isabs(value):
        return os.path.normpath(value)
    if not base:
        return None
    return os.path.normpath(os.path.join(base, value))


def known_dir(value, base):
    """`resolve_dir` for a word as it was typed: ~ and $HOME are filled in, and
    a value that starts with another variable gives None (indeterminate).
    """
    value = HOME_RE.sub(lambda m: os.path.expanduser("~"), value)
    if value.startswith(("$", "~")):  # also `~-`, the folder before this one
        return None
    return resolve_dir(value, base)


def derive_clone_dirname(source):
    """Mirror git's own rule for the implicit clone destination: the
    basename of the source (URL, scp-like remote, or local path), with a
    trailing .git stripped.
    """
    name = source.rstrip("/")
    name = re.split(r"[/:]", name)[-1]
    if name.endswith(".git"):
        name = name[:-4]
    return name or None


def parse_git(tokens, payload_cwd):
    """tokens[0] == 'git'. Returns (kind, resolved_target_or_None,
    effective_cwd) for worktree-add/clone, or None if this is some other
    git subcommand (worktree list/prune/remove/... are intentionally left
    alone here).
    """
    i = 1
    base = payload_cwd  # where git runs, or None when that is not known
    cwd = payload_cwd  # the last folder that was known
    while i < len(tokens):
        t = tokens[i]
        if t == "-C":
            if i + 1 >= len(tokens):
                return None
            base = known_dir(tokens[i + 1], base)
            cwd = base or cwd
            i += 2
            continue
        if t.startswith("-C") and len(t) > 2:
            base = known_dir(t[2:], base)
            cwd = base or cwd
            i += 1
            continue
        break

    if i >= len(tokens):
        return None

    sub = tokens[i]
    if sub == "worktree":
        # Only `worktree add` creates a directory outside the registry;
        # list/status/prune/remove/lock/unlock are read/maintenance ops.
        if i + 1 < len(tokens) and tokens[i + 1] == "add":
            return finish_target("worktree_add", tokens[i + 2 :], base, cwd)
        return None
    if sub == "clone":
        return finish_target("clone", tokens[i + 1 :], base, cwd)
    return None


def finish_target(kind, args, base, cwd):
    # For `worktree add`, worktree_add_path skips options and their values
    # and takes the first remaining argument, so a trailing commit-ish is
    # never read as the path. For `clone`, see clone_target.
    if kind == "clone":
        resolved = clone_target(clone_positionals(args, CLONE_VALUE_OPTS), base)
    else:
        path = worktree_add_path(args)
        resolved = known_dir(path, base) if path else None
    # With an unknown target the caller falls back on the last known folder.
    # With a known one it must not take that folder for the repo git runs in.
    return (kind, resolved, base if resolved else cwd)


def clone_target(positional, base):
    """Where a clone lands: `URL DIR`, or a folder named after URL."""
    if len(positional) == 1:
        derived = derive_clone_dirname(positional[0])
        return known_dir(derived, base) if derived else None
    if not positional:
        return None
    # More than two means that an option not listed here took a value. The
    # folder is then most likely the last one.
    return known_dir(positional[1 if len(positional) == 2 else -1], base)


# `git clone` options that take a value in the next token.
CLONE_VALUE_OPTS = {
    "-b", "--branch", "-o", "--origin", "-u", "--upload-pack", "-c", "--config",
    "--depth", "--reference", "--reference-if-able", "--separate-git-dir",
    "--template", "-j", "--jobs", "--filter", "--shallow-since",
    "--shallow-exclude", "--server-option", "--bundle-uri", "--ref-format",
    "--revision",
}  # fmt: skip
GH_CLONE_VALUE_OPTS = {"-u", "--upstream-remote-name"}


def takes_next(option, value_opts):
    """True when OPTION takes the next token as its value: `--depth`, `-b`, and
    also `-qb`, where the last letter of a group is the option."""
    if option in value_opts:
        return True
    if not re.fullmatch(r"-[A-Za-z]{2,}", option):
        return False
    first = next((k for k, c in enumerate(option[1:], 1) if "-" + c in value_opts), None)
    return first == len(option) - 1


def clone_positionals(args, value_opts):
    """The arguments that are not an option or an option's value."""
    out = []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--":
            return out + args[i + 1 :]
        if a.startswith("-"):
            i += 2 if takes_next(a, value_opts) else 1
            continue
        out.append(a)
        i += 1
    return out


# `git worktree add` options that take a value in the next token.
WORKTREE_VALUE_OPTS = {"-b", "-B", "--reason"}


def worktree_add_path(args):
    """The <path> of `git worktree add [options] <path> [<commit-ish>]`: the
    first argument that is not an option or an option's value. A trailing
    commit-ish such as HEAD is therefore never mistaken for the path.
    """
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--":
            return args[i + 1] if i + 1 < len(args) else None
        if a in WORKTREE_VALUE_OPTS:
            i += 2
            continue
        if a.startswith("-"):
            i += 1
            continue
        return a
    return None


def parse_gh(tokens, payload_cwd):
    if len(tokens) < 3 or tokens[1] != "repo" or tokens[2] != "clone":
        return None
    # Git's own options come after `--`: `gh repo clone o/r DIR -- --depth 1`.
    args = tokens[3:]
    if "--" in args:
        args = args[: args.index("--")]
    positional = clone_positionals(args, GH_CLONE_VALUE_OPTS)
    return ("gh_clone", clone_target(positional, payload_cwd), payload_cwd)


GROVE_HELP_FLAGS = {"-h", "--help"}


def parse_grove(tokens):
    """tokens[0] is grove. Returns "grove_list" or "grove_done_force" when
    the segment is one of the denied invocations, else None. Global flags
    (-v, --verbose, --repo X) may come before the subcommand. `--help`
    anywhere allows the call, and `grove repo list` is a different command.
    `grove list --no-status` is denied too: it should skip the scan, but it
    has not been timed on this machine yet.
    """
    i = 1
    while i < len(tokens):
        t = tokens[i]
        if t == "--repo":
            i += 2
            continue
        if t.startswith("--repo=") or t == "--verbose" or re.fullmatch(r"-v+", t):
            i += 1
            continue
        break
    if i >= len(tokens):
        return None
    sub, rest = tokens[i], tokens[i + 1 :]
    if GROVE_HELP_FLAGS & set(rest):
        return None
    if sub == "list":
        return "grove_list"
    if sub == "done" and "--force" in rest:
        return "grove_done_force"
    return None


def classify_segment(raw_segment, payload_cwd):
    try:
        tokens = split_words(raw_segment)
    except ValueError:
        return None
    tokens = strip_wrappers(tokens)
    if not tokens:
        return None
    head = tokens[0]
    if head == "git":
        return parse_git(tokens, payload_cwd)
    if head == "gh":
        return parse_gh(tokens, payload_cwd)
    if os.path.basename(head) == "grove":
        kind = parse_grove(tokens)
        return (kind, None, None) if kind else None
    return None


def find_guard(path, workdirs):
    """Return the guarded work_dir PATH sits under, or None. `.scratch`
    subtrees of a work_dir are explicitly exempt (grove gc TTL-sweeps them).
    """
    if not path:
        return None
    norm = os.path.normpath(path)
    for wd in workdirs:
        wd = os.path.normpath(wd)
        if norm != wd and not norm.startswith(wd + os.sep):
            continue
        scratch_prefix = wd + os.sep + ".scratch"
        if norm == scratch_prefix or norm.startswith(scratch_prefix + os.sep):
            continue
        return wd
    return None


# What `cd` may have beside the folder: its options and a redirect like 2>/dev/null.
CD_RE = re.compile(r"(?:cd|pushd|popd)(?:\s|$)")
CD_SKIP_RE =re.compile(r"-[LPe@]+$|--$|(?:\d*|&)[<>]+&?[^<>&]")


def cwd_after(segment, cwd, start):
    """The cwd after SEGMENT. Only `cd`, `pushd` and `popd` change it. A folder
    that is not known (a variable, `cd -`, `popd`) gives START, so the check
    judges as if there was no `cd`.
    """
    try:
        tokens = split_words(segment)
    except ValueError:
        return start
    if tokens[:1] == ["popd"] or tokens == ["pushd"]:
        return start
    if not tokens or tokens[0] not in ("cd", "pushd"):
        return cwd
    args = [t for t in tokens[1:] if not CD_SKIP_RE.match(t)]
    if len(args) > 1 or (args and args[0][0:1] in ("-", "+")):
        return start
    return known_dir(args[0] if args else "~", cwd) or start


def segments_with_cwd(command, start):
    """Yields (segment, cwd it runs in). A `cd` counts for what follows it, and
    one inside `( )`, `$( )` or backticks only until that part ends.
    """
    blanked = blank_data_regions(command)
    bounds = [(m.start(), m.end(), m.group(0)) for m in SEPARATOR_RE.finditer(blanked)]
    bounds.append((len(command), len(command), ""))
    cwd = start
    outer = []  # (what opened it, the cwd before it)
    pos = 0
    before = ""
    for begin, end, sep in bounds:
        part = blanked[pos:begin]
        # `( cmd`, `{ cmd`: the command starts after the bracket. Look for it in
        # the original text, where a quoted first word is not blank.
        raw = command[pos:begin]
        lead = len(raw) - len(raw.lstrip("({ \t"))
        outer += [("(", cwd)] * part[:lead].count("(")
        # The command ends at the first ) that closes something opened before it.
        depth = 0
        stop = len(part)
        for k in range(lead, len(part)):
            if part[k - 1 : k] == "\\":
                continue  # an escaped bracket
            depth += {"(": 1, ")": -1}.get(part[k], 0)
            if depth < 0:
                stop = k
                break
        if part[lead:stop].strip():
            segment = command[pos + lead : pos + stop]
            yield segment, cwd
            if stop == len(part) and sep in ("$(", "`"):
                # `cd $(cmd)`: the rest of this command is not known. The cwd
                # counts again after the matching ).
                if CD_RE.match(segment):
                    cwd = start
            elif "|" not in (before, sep):  # each side of a pipe is its own shell
                cwd = cwd_after(segment, cwd, start)
        for ch in part[stop:]:
            if ch == "(":
                outer.append(("(", cwd))
            elif ch == ")" and outer and outer[-1][0] == "(":
                cwd = outer.pop()[1]
        if sep == "$(":
            outer.append(("(", cwd))
        elif sep == "`":
            if outer and outer[-1][0] == "`":
                cwd = outer.pop()[1]
            else:
                outer.append(("`", cwd))
        pos = end
        before = sep


def main():
    command = os.environ.get("GROVE_GUARD_COMMAND", "")
    payload_cwd = os.environ.get("GROVE_GUARD_CWD", "") or None
    workdirs = [w for w in os.environ.get("GROVE_GUARD_WORKDIRS", "").splitlines() if w.strip()]
    if not command or not workdirs:
        return 0

    for segment, cwd in segments_with_cwd(command, payload_cwd):
        result = classify_segment(segment, cwd)
        if result is None:
            continue
        kind, resolved, effective_cwd = result
        if kind.startswith("grove_"):
            print(f"{kind}\t{segment.strip()}")
            return 0
        if resolved is not None:
            guard = find_guard(resolved, workdirs)
            if guard:
                print(f"worktree\t{resolved}")
                return 0
        else:
            # Target undeterminable. Fail CLOSED only if we're already
            # inside a guarded tree -- otherwise this is almost certainly
            # unrelated to grove and failing open avoids nuisance blocks.
            guard = find_guard(effective_cwd, workdirs)
            if guard:
                print(f"worktree\t{effective_cwd} (target undeterminable; failing closed because cwd is inside {guard})")
                return 0
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        # Any unexpected parse error of our own inputs: allow. The one
        # deliberate fail-closed path is the indeterminate-target branch
        # above, not a crash here.
        sys.exit(0)
