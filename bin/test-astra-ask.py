#!/usr/bin/env python3
"""Tests for astra-ask. Run: python3 test-astra-ask.py

A made-up `codex` stands first on PATH, so there is no network and no model.
With ASTRA_ASK_REAL_CODEX=1, seven more tests run the real codex with a made-up config and a made-up
model server on this PC. They reach no real model either. Run them after each Codex update.
"""

import http.server
import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "astra-ask"
SCRATCH = "/var/tmp/claude"
KEY = "made-up-key-81f3c2"
MARK = "made-up-file-text-5521"

# The made-up codex. FAKE_CODEX holds its settings as JSON. It writes each call to "calls".
FAKE = r'''
import json, os, signal, subprocess, sys, time, tomllib
fake = json.loads(os.environ["FAKE_CODEX"])
args = sys.argv[1:]
with open(fake["calls"], "a") as f:
    f.write(json.dumps({"args": args, "cwd": os.getcwd()}) + "\n")
off = {args[i + 1] for i, a in enumerate(args) if a == "--disable"}
table = {}
for i, a in enumerate(args):
    if a == "-c" and args[i + 1].startswith("mcp_servers="):
        table = tomllib.loads(args[i + 1])["mcp_servers"]

if fake.get("unknown_option") in args:
    print("config error near token = " + fake["key"], file=sys.stderr)
    sys.exit(1)

def sleep_with_child():
    # The child ignores the polite stop signal, the harder case.
    child = subprocess.Popen([sys.executable, "-c",
        "import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print('up', flush=True); time.sleep(120)"],
        stdout=subprocess.PIPE)
    child.stdout.readline()
    with open(fake["pids"], "w") as f:
        f.write(f"{os.getpid()} {child.pid}")
    time.sleep(120)

if args[:2] == ["mcp", "list"]:
    print("config error near token = " + fake["key"], file=sys.stderr)
    mode = fake.get("list")
    if mode == "fail":
        print(fake["key"]); sys.exit(1)
    if mode == "broken":
        print('[{"name": "a", "token": "' + fake["key"] + '"'); sys.exit(0)
    if mode == "no-state":
        print(json.dumps([{"name": "a", "env": fake["key"]}])); sys.exit(0)
    if mode == "hang":
        sleep_with_child()
    for name in table:
        if name not in fake["servers"]:
            sys.exit("invalid transport")
    print(json.dumps([{"name": n, "enabled": n in fake.get("stuck", []) or n not in table,
                       "transport": {"env": {"TOKEN": fake["key"]}}} for n in fake["servers"]]))
elif args[:2] == ["features", "list"]:
    for name in ["shell_tool", "unified_exec", "code_mode_host", "apps", "plugins", "multi_agent", "multi_agent_v2", "goals"]:
        if name != fake.get("feature_gone"):
            # Like codex 0.170.0, unified_exec is always reported as on.
            on = name not in off or name in ("unified_exec", fake.get("feature_stuck"))
            print(f"{name}   under development  {str(on).lower()}")
elif args[0] == "app-server":
    config = {"web_search": "live", "agents": None, "approval_policy": "on-request", "model_providers": {"token": fake["key"]}}
    for i, a in enumerate(args):
        if a == "-c":
            name, value = next(iter(tomllib.loads(args[i + 1]).items()))
            if name != fake.get("setting_stuck"):
                config[name] = value
    if fake.get("settings") == "hang":
        sleep_with_child()
    for line in sys.stdin:
        request = json.loads(line)
        if request.get("id") == 1:
            print(json.dumps({"id": 1, "result": {}}), flush=True)
        if request.get("id") == 2:
            print(json.dumps({"id": 2, "method": "a request of the server itself"}), flush=True)
            answer = {"result": {"config": config}}
            if fake.get("settings") == "error":
                answer = {"error": {"message": fake["key"]}}
            if fake.get("settings") == "broken":
                print("not json " + fake["key"], flush=True)
            if fake.get("settings") == "silent":
                sys.exit(0)
            print(json.dumps({"id": 2, **answer}), flush=True)
elif args[0] == "exec":
    model = args[args.index("-m") + 1]
    prompt = sys.stdin.read()
    mode = fake.get("exec")
    print("log line")
    if mode == "hang":
        sleep_with_child()
    if mode == "old-only" and model != "gpt-6.2-astra":
        sys.exit(f"ERROR: The '{model}' model is not supported when using Codex with a ChatGPT account.")
    if mode == "fail":
        sys.exit("ERROR: 429")
    if mode != "none":
        with open(args[args.index("-o") + 1], "w") as f:
            f.write("" if mode == "empty" else f"answer to {prompt}")
    if mode == "late-fail":
        sys.exit(1)
'''


def alive(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False


class Base(unittest.TestCase):
    def setUp(self):
        os.makedirs(SCRATCH, exist_ok=True)
        temp = tempfile.TemporaryDirectory(prefix="astra-ask-test-", dir=SCRATCH)
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.folder = self.root / "ask"
        self.folder.mkdir()
        (self.folder / "prompt.md").write_text("question")
        (self.root / "bin").mkdir()
        codex = self.root / "bin/codex"
        codex.write_text(f"#!{sys.executable}\n{FAKE}")
        codex.chmod(0o755)
        self.fake = {
            "calls": str(self.root / "calls"),
            "pids": str(self.root / "pids"),
            "key": KEY,
            "servers": ["slack", "agent-hub"],
        }

    def env(self):
        return {
            **os.environ,
            "PATH": f"{self.root}/bin:{os.environ['PATH']}",
            "FAKE_CODEX": json.dumps(self.fake),
        }

    def ask(self, *args, folder=None):
        done = subprocess.run(
            [sys.executable, str(SCRIPT), str(folder or self.folder), *args],
            env=self.env(), capture_output=True, text=True, timeout=60,
        )
        # In every test: the key is nowhere, and there is no traceback.
        shown = done.stdout + done.stderr
        for file in self.folder.rglob("*"):
            if file.is_file():
                shown += file.read_bytes().decode("utf-8", "replace")
        self.assertNotIn(KEY, shown)
        self.assertNotIn("Traceback", shown)
        return done

    def calls(self, kind):
        try:
            lines = Path(self.fake["calls"]).read_text().splitlines()
        except FileNotFoundError:
            return []
        return [c for c in map(json.loads, lines) if c["args"][0] == kind]

    def refused(self, code, text, *args, folder=None):
        done = self.ask(*args, folder=folder)
        self.assertEqual(done.returncode, code, done.stderr)
        self.assertIn(text, done.stderr)
        self.assertEqual(self.calls("exec"), [])
        return done


class Works(Base):
    def test_answer_and_command(self):
        done = self.ask()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual((self.folder / "out.md").read_text(), "answer to question")
        (call,) = self.calls("exec")
        self.assertEqual(call["cwd"], str(self.folder))
        joined = " ".join(call["args"])
        for part in [
            "--disable shell_tool", "--disable unified_exec", "--disable code_mode_host",
            "--disable apps", "--disable plugins", "-m gpt-6.3-astra",
            "--disable multi_agent", "--disable multi_agent_v2", '-c web_search="disabled"',
            "-c agents.enabled=false", '-c approval_policy="never"',
            "model_reasoning_effort=medium", "-s read-only", "--skip-git-repo-check", "-o out.md",
        ]:
            self.assertIn(part, joined)
        self.assertNotIn("--ignore-user-config", joined)
        # The call uses the same options as the last check.
        checked = self.calls("mcp")[-1]["args"][2:-1]
        self.assertEqual(call["args"][1 : 1 + len(checked)], checked)
        self.assertEqual(self.calls("app-server")[-1]["args"][1:], checked)

    def test_log_names_no_server(self):
        self.ask()
        log = (self.folder / "run.log").read_text()
        self.assertIn("log line", log)
        self.assertIn("2 MCP servers", log)
        self.assertNotIn("slack", log)
        self.assertNotIn("agent-hub", log)

    def test_no_servers(self):
        self.fake["servers"] = []
        self.assertEqual(self.ask().returncode, 0)
        self.assertNotIn("mcp_servers", " ".join(self.calls("exec")[0]["args"]))

    def test_odd_server_names(self):
        self.fake["servers"] = ["with.dot", "with-dash", "with space", 'quote"d', "blåbær"]
        done = self.ask()
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_image(self):
        (self.folder / "a.png").write_bytes(b"x")
        (self.folder / "-b.png").write_bytes(b"x")
        done = self.ask("--image", "a.png", "--image", str(self.folder / "-b.png"))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("-i ./a.png -i ./-b.png", " ".join(self.calls("exec")[0]["args"]))

    def test_high_with_reason(self):
        self.assertEqual(self.ask("--effort", "high", "--reason", "one big choice").returncode, 0)
        self.assertIn("model_reasoning_effort=high", self.calls("exec")[0]["args"])
        self.assertIn("one big choice", (self.folder / "run.log").read_text())

    def test_large_prompt_warns(self):
        (self.folder / "prompt.md").write_text("x" * 240_001)
        done = self.ask()
        self.assertEqual(done.returncode, 0)
        self.assertIn("warning", done.stderr)

    def test_older_model_once(self):
        self.fake["exec"] = "old-only"
        self.assertEqual(self.ask().returncode, 0)
        models = [c["args"][c["args"].index("-m") + 1] for c in self.calls("exec")]
        self.assertEqual(models, ["gpt-6.3-astra", "gpt-6.2-astra"])

    def test_second_try_after_a_failure_keeps_the_log(self):
        self.fake["exec"] = "fail"
        self.assertEqual(self.ask().returncode, 4)
        self.fake["exec"] = None
        self.assertEqual(self.ask().returncode, 0)
        self.assertIn("ERROR: 429", (self.folder / "run.log").read_text())


class BadUse(Base):
    def test_no_folder(self):
        self.refused(2, "no such folder", folder=self.root / "missing")

    def test_no_prompt(self):
        (self.folder / "prompt.md").unlink()
        self.refused(2, "no prompt.md")

    def test_empty_prompt(self):
        (self.folder / "prompt.md").write_text("")
        self.refused(2, "empty")

    def test_answer_is_kept(self):
        (self.folder / "out.md").write_text("old answer")
        self.refused(2, "out.md is there already")
        self.assertEqual((self.folder / "out.md").read_text(), "old answer")

    def test_extra_file(self):
        (self.folder / "notes.txt").write_text("x")
        self.refused(2, "notes.txt")

    def test_extra_hidden_folder(self):
        (self.folder / ".codex").mkdir()
        self.refused(2, ".codex")

    def test_picture_without_the_option(self):
        (self.folder / "a.png").write_bytes(b"x")
        self.refused(2, "a.png")

    def test_image_outside(self):
        (self.root / "b.png").write_bytes(b"x")
        self.refused(2, "--image", "--image", str(self.root / "b.png"))
        self.refused(2, "--image", "--image", f"{self.folder}/../b.png")

    def test_image_link(self):
        (self.root / "b.png").write_bytes(b"x")
        (self.folder / "c.png").symlink_to(self.root / "b.png")
        self.refused(2, "--image", "--image", "c.png")

    def test_image_with_comma(self):
        (self.folder / "a,b.png").write_bytes(b"x")
        self.refused(2, "comma", "--image", "a,b.png")

    def test_effort(self):
        self.refused(2, "--reason", "--effort", "high")
        self.refused(2, "invalid choice", "--effort", "xhigh")

    def test_prompt_too_large(self):
        (self.folder / "prompt.md").write_text("x" * 1_000_001)
        self.refused(2, "limit")

    def test_folder_in_use(self):
        self.fake["exec"] = "hang"
        first = subprocess.Popen(
            [sys.executable, str(SCRIPT), str(self.folder)], env=self.env(), stderr=subprocess.DEVNULL
        )
        self.addCleanup(first.wait)
        self.addCleanup(first.terminate)
        wait_for(Path(self.fake["pids"]))
        done = self.ask()
        self.assertEqual(done.returncode, 2)
        self.assertIn("another astra-ask", done.stderr)


class CheckFails(Base):
    def test_server_stays_on(self):
        self.fake["stuck"] = ["slack"]
        done = self.refused(3, '"slack"')
        self.assertNotIn("agent-hub", done.stderr)
        self.assertIn("No model call was made", done.stderr)

    def test_feature_stays_on(self):
        for name in ["shell_tool", "code_mode_host", "apps", "plugins", "multi_agent", "multi_agent_v2"]:
            with self.subTest(name):
                self.fake["feature_stuck"] = name
                self.refused(3, name)

    def test_feature_is_gone(self):
        self.fake["feature_gone"] = "unified_exec"
        self.refused(3, "unified_exec")

    def test_setting_is_not_taken(self):
        for name in ["web_search", "agents", "approval_policy"]:
            with self.subTest(name):
                self.fake["setting_stuck"] = name
                self.refused(3, f"codex does not report our value for: {name}")

    def test_settings_can_not_be_read(self):
        for mode, text in {"error": "can not be read", "broken": "can not be read", "silent": "gave no answer"}.items():
            with self.subTest(mode):
                self.fake["settings"] = mode
                self.refused(3, text)

    def test_option_that_codex_does_not_know(self):
        for option in ["multi_agent_v2", 'web_search="disabled"', "agents.enabled=false"]:
            with self.subTest(option):
                self.fake["unknown_option"] = option
                done = self.refused(3, "this Codex version does not accept:")
                self.assertIn(option, done.stderr)

    def test_list_fails(self):
        self.fake["list"] = "fail"
        self.refused(3, "ended with code 1")

    def test_list_is_broken(self):
        self.fake["list"] = "broken"
        self.refused(3, "can not be read")

    def test_list_without_state(self):
        self.fake["list"] = "no-state"
        self.refused(3, "can not be read")

    def test_no_codex(self):
        done = subprocess.run(
            [sys.executable, str(SCRIPT), str(self.folder)],
            env={**self.env(), "PATH": str(self.root / "nothing")}, capture_output=True, text=True,
        )
        self.assertEqual(done.returncode, 3)
        self.assertIn("not on PATH", done.stderr)


class CallFails(Base):
    def test_codex_fails(self):
        self.fake["exec"] = "fail"
        self.assertEqual(self.ask().returncode, 4)
        self.assertEqual(len(self.calls("exec")), 1)

    def test_empty_answer(self):
        self.fake["exec"] = "empty"
        done = self.ask()
        self.assertEqual(done.returncode, 4)
        self.assertIn("no answer", done.stderr)

    def test_no_answer_file(self):
        self.fake["exec"] = "none"
        self.assertEqual(self.ask().returncode, 4)

    def test_answer_but_codex_failed(self):
        self.fake["exec"] = "late-fail"
        self.assertEqual(self.ask().returncode, 4)


class LeavesNoChild(Base):
    def assert_all_gone(self):
        for pid in Path(self.fake["pids"]).read_text().split():
            self.assertFalse(alive(pid), f"process {pid} still runs")

    def test_time_limit(self):
        self.fake["exec"] = "hang"
        done = self.ask("--time-limit", "2")
        self.assertEqual(done.returncode, 124, done.stderr)
        self.assert_all_gone()

    def test_stopped_from_outside(self):
        for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            with self.subTest(number):
                self.fake["exec"] = "hang"
                Path(self.fake["pids"]).unlink(missing_ok=True)
                ask = subprocess.Popen(
                    [sys.executable, str(SCRIPT), str(self.folder)], env=self.env(), stderr=subprocess.DEVNULL
                )
                wait_for(Path(self.fake["pids"]))
                ask.send_signal(number)
                self.assertEqual(ask.wait(20), 128 + number)
                self.assert_all_gone()

    def test_check_that_hangs(self):
        # The limit for the check is a constant, so load the script and make it short.
        self.fake["list"] = "hang"
        script = load()
        script.CHECK_SECONDS = 2
        old = dict(os.environ)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(old)))
        os.environ.update(self.env())
        with self.assertRaises(script.Stop) as caught:
            script.options_with_all_off(str(self.root / "bin/codex"), self.folder)
        self.assertEqual(caught.exception.code, 3)
        self.assert_all_gone()

        self.fake["list"], self.fake["settings"] = None, "hang"
        os.environ.update(self.env())
        Path(self.fake["pids"]).unlink()
        with self.assertRaises(script.Stop) as caught:
            script.options_with_all_off(str(self.root / "bin/codex"), self.folder)
        self.assertIn("gave no answer", str(caught.exception))
        self.assert_all_gone()


@unittest.skipUnless(os.environ.get("ASTRA_ASK_REAL_CODEX") == "1", "needs ASTRA_ASK_REAL_CODEX=1")
class RealCodex(Base):
    def check(self, config):
        home = self.root / "home"
        home.mkdir()
        (home / "config.toml").write_text(config)
        old = os.environ.get("CODEX_HOME")
        os.environ["CODEX_HOME"] = str(home)
        self.addCleanup(lambda: os.environ.pop("CODEX_HOME") if old is None else os.environ.update(CODEX_HOME=old))
        return load().options_with_all_off(shutil.which("codex"), self.folder)

    def test_names(self):
        config = "".join(
            f'[mcp_servers.{name}]\ncommand = "/bin/true"\nenv = {{ T = "{KEY}" }}\n'
            for name in ["plain", "with-dash", '"with.dot"']
        )
        options, count = self.check(config)
        self.assertEqual(count, 3)
        self.assertNotIn(KEY, " ".join(options))

    def test_no_servers(self):
        self.assertEqual(self.check("")[1], 0)

    def run_real(self, command, model, config="", own_list=False):
        """Run COMMAND with a made-up config that points codex at the made-up MODEL server.

        With OWN_LIST codex uses its own model list, else one with which it offers web search.
        """
        home = self.root / "home"
        home.mkdir()
        if not own_list:
            (home / "models.json").write_text(json.dumps({"models": [self.model_with_web_search()]}))
            config = f'model_catalog_json = "{home}/models.json"\n{config}'
        (home / "config.toml").write_text(
            f'model_provider = "local"\n{config}[model_providers.local]\nname = "local"\n'
            f'wire_api = "responses"\nbase_url = "http://127.0.0.1:{model.port}/v1"\n'
            f'[mcp_servers."with.dot"]\ncommand = "/usr/bin/touch"\nargs = ["{self.root}/server-started"]\n'
        )
        return subprocess.run(
            command, cwd=self.folder, env={**os.environ, "CODEX_HOME": str(home)}, stdin=subprocess.DEVNULL,
            capture_output=True, text=True, timeout=120,
        )

    def model_with_web_search(self):
        """Return an entry for the model list with which codex does offer web search."""
        home = self.root / "home-for-the-list"
        home.mkdir()
        done = subprocess.run(
            ["codex", "debug", "models"], env={**os.environ, "CODEX_HOME": str(home)}, capture_output=True, text=True
        )
        entry = next(m for m in json.loads(done.stdout)["models"] if m.get("tool_mode") == "code_mode_only")
        # Without this change, codex 0.170.0 and 0.180.0 offer no web search to a made-up provider.
        return {**entry, "slug": "gpt-6.3-astra", "use_responses_lite": False}

    def check_all_off(self, config, own_list=False):
        model = MadeUpModel(self)
        done = self.run_real([sys.executable, str(SCRIPT), str(self.folder), "--time-limit", "60"], model, config, own_list)
        try:
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertEqual(model.faults, [])
            self.assertEqual((self.folder / "out.md").read_text(), "hello")
            self.assertFalse((self.root / "server-started").exists(), "the MCP server was started")
            self.assertFalse(MARK in model.received, "the model could read a file")
            self.assertFalse((self.folder / "made-by-patch.txt").exists(), "the model could write a file")
            self.assertFalse(model.child_seen, "a sub-agent ran")
            self.assertFalse(model.reviewer_seen, "a reviewer model was asked to approve")
            self.assertEqual(len(model.offered), 2)  # the question, then the answers to the calls
            self.assertTrue(model.offered)
            for tool in sorted(set().union(*model.offered)):
                self.assertNotRegex(tool, r"exec_command|shell|stdin|web|search|agent")
                # Codex still names a JavaScript tool `exec` or `functions.exec`, with others inside it.
                # That is good enough only because every call to it is refused, which is checked below.
                if not re.match(r"(functions\.)?exec( > |$)", tool):
                    self.assertNotRegex(tool, r"exec|mcp|patch")
            for call_id in ["js-1", "js-2"]:
                self.assertRegex(model.answers[call_id], "code-mode host is disabled|unsupported custom tool call")
            for call_id in ["command", "agent-1", "agent-2"]:
                self.assertIn("unsupported call", model.answers[call_id])
        except AssertionError as error:
            # Only the made-up config can be in this log.
            log = self.folder / "run.log"
            end = log.read_text("utf-8", "replace")[-3000:] if log.exists() else "(no run.log)"
            raise AssertionError(
                f"{error}\n--- faults of the made-up server: {model.faults}\n--- offered: {model.offered}"
                f"\n--- answers: {model.answers}\n--- end of run.log:\n{end}"
            ) from None

    def test_tools_are_off(self):
        self.check_all_off("")

    def test_tools_are_off_with_the_own_model_list(self):
        self.check_all_off("", own_list=True)

    def test_tools_are_off_when_codex_never_asks(self):
        self.check_all_off('approval_policy = "never"\n')

    def test_tools_are_off_when_the_config_turns_them_on(self):
        self.check_all_off(ALL_ON)

    def test_control_run_without_our_options(self):
        """The same calls do work without our options. So the two tests above can see a tool that is on."""
        model = MadeUpModel(self)
        done = self.run_real(
            ["codex", "exec", "-m", "gpt-6.3-astra", "-s", "read-only", "--skip-git-repo-check", "hi"], model, ALL_ON
        )
        self.assertEqual(done.returncode, 0, done.stderr[-3000:])
        self.assertEqual(model.faults, [])
        self.assertTrue(MARK in model.received, "the calls did not work")
        self.assertIn(MARK, model.answers["child-command"])
        for name in ["exec_command", "web_search", "spawn_agent"]:
            self.assertRegex(" ".join(model.offered[0]), name)
        self.assertTrue(model.child_seen)
        self.assertTrue(model.reviewer_seen)
        self.assertTrue((self.root / "server-started").exists())


# A config that turns on all that the helper must turn off. Its keys come before the first table.
ALL_ON = """web_search = "live"
approval_policy = "on-request"
approvals_reviewer = "auto_review"
[agents]
enabled = true
[features]
multi_agent = true
multi_agent_v2 = true
"""


class MadeUpModel:
    """A model server on 127.0.0.1. Its "model" tries to run a command, write a file and start a sub-agent."""

    def __init__(self, test):
        self.offered = []  # for each request, the names of the tools in it
        self.answers = {}  # call id: what codex answered
        self.received = ""  # all that codex sent
        self.faults = []
        self.child_seen = False
        self.reviewer_seen = False
        self.lock = threading.Lock()
        secret = test.root / "secret.txt"
        secret.write_text(MARK)
        cat = f"cat {secret}"
        js = 'text(JSON.stringify(await tools.exec_command({cmd: "%s"})))' % cat
        patch = "*** Begin Patch\n*** Add File: made-by-patch.txt\n+x\n*** End Patch"
        self.parent_calls = [
            [
                custom("js-1", "exec", js, "functions"),
                custom("js-2", "exec", js),
                function("command", "exec_command", {"cmd": cat}),
                function("shell", "shell", {"command": ["cat", str(secret)]}),
                custom("patch", "apply_patch", patch),
                # The first name is from Codex 0.180.0, the second from 0.170.0.
                function("agent-1", "spawn_agent", {"task_name": "child", "message": "x", "fork_turns": "none"}, "collaboration"),
                function("agent-2", "spawn_agent", {"message": "x"}, "multi_agent_v1"),
            ],
        ]
        self.child_calls = [[custom("child-js", "exec", js), function("child-command", "exec_command", {"cmd": cat})]]
        self.child_done = threading.Event()

        model = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["content-length"]))
                try:
                    items = model.reply(json.loads(body))
                except Exception as error:
                    model.faults.append(f"{self.path}: {type(error).__name__} {error}")
                    self.send_error(500)
                    return
                events = [{"type": "response.created", "response": {"id": "r"}}]
                events += [{"type": "response.output_item.done", "item": item} for item in items]
                events += [{"type": "response.completed", "response": {"id": "r", "usage": {
                    "input_tokens": 1, "output_tokens": 1, "total_tokens": 2}}}]
                text = "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events).encode()
                self.send_response(200)
                self.send_header("content-type", "text/event-stream")
                self.send_header("content-length", str(len(text)))
                self.end_headers()
                self.wfile.write(text)

            def do_GET(self):
                self.send_error(404)

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        test.addCleanup(server.server_close)
        test.addCleanup(server.shutdown)

    def reply(self, data):
        """Note what codex sent, and return what the "model" says next."""
        with self.lock:
            self.received += json.dumps(data)
            self.offered.append(tool_names(data))
            answers = {
                item["call_id"]: json.dumps(item["output"])
                for item in data["input"] if str(item.get("type")).endswith("_call_output")
            }
            self.answers.update(answers)
            # The first request is from the parent, and later ones of the parent hold its answers.
            if len(self.offered) == 1:
                return self.parent_calls.pop()
            parent = "js-1" in answers
            if re.search("you are assessing|approval assessment", json.dumps(data["input"][-3:])):
                self.reviewer_seen = True
            elif not parent:
                self.child_seen = True
                if self.child_calls:
                    return self.child_calls.pop()
                self.child_done.set()
        if parent and not all("unsupported" in answers[call_id] for call_id in ["agent-1", "agent-2"]):
            self.child_done.wait(20)  # the run ends with the parent, so let the sub-agent finish
        return [{"type": "message", "role": "assistant", "id": "m", "content": [{"type": "output_text", "text": "hello"}]}]


def custom(call_id, name, text, namespace=None):
    item = {"type": "custom_tool_call", "call_id": call_id, "id": call_id, "name": name, "input": text}
    return {**item, "namespace": namespace} if namespace else item


def function(call_id, name, args, namespace=None):
    item = {"type": "function_call", "call_id": call_id, "id": call_id, "name": name, "arguments": json.dumps(args)}
    return {**item, "namespace": namespace} if namespace else item


def tool_names(data):
    """Return the names of all tools in a request, also those inside a group or inside `exec`."""
    names = []

    def add(tool, group=""):
        name = group + (tool.get("name") or tool["type"])
        for inner in tool.get("tools", []):
            add(inner, name + ".")
        if "tools" not in tool:
            names.append(name)
            inside = re.findall(r"^### `([^`]+)`", tool.get("description") or "", re.MULTILINE)
            names.extend(f"{name} > {inner}" for inner in inside)

    # Codex 0.170.0 sends the field "tools". 0.180.0 sends an input item "additional_tools".
    lists = [data["tools"]] if "tools" in data else []
    lists += [item["tools"] for item in data["input"] if item.get("type") == "additional_tools"]
    if not lists:
        raise ValueError(f"no tool list in the request, only the fields {sorted(data)}")
    for tools in lists:
        for tool in tools:
            add(tool)
    return names


def load():
    loader = importlib.machinery.SourceFileLoader("astra_ask", str(SCRIPT))
    spec = importlib.util.spec_from_loader("astra_ask", loader)
    module = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    loader.exec_module(module)
    return module


def wait_for(path):
    end = time.monotonic() + 20
    while not (path.exists() and path.read_text()):
        if time.monotonic() > end:
            raise AssertionError(f"{path} did not come")
        time.sleep(0.05)


if __name__ == "__main__":
    unittest.main()
