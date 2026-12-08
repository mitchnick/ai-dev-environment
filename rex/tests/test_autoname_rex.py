"""Tests for herdr-app-autoname's Rex backend, with a fake rex CLI and no model calls.

Run: python3 -B -m unittest discover -s rex/tests -p 'test_*.py' -v
"""

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parent.parent.parent
SCRIPT = REPO / "herdr-app" / "bin" / "herdr-app-autoname"
loader = importlib.machinery.SourceFileLoader("herdr_app_autoname", str(SCRIPT))
spec = importlib.util.spec_from_file_location("herdr_app_autoname", SCRIPT, loader=loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

S1 = "session:01a2253a-0000-7000-8000-000000000001"
S2 = "session:01a2253a-0000-7000-8000-000000000002"
W1 = "window:01a2253a-0000-7000-8000-0000aaaa0001"
W2 = "window:01a2253a-0000-7000-8000-0000aaaa0002"
W3 = "window:01a2253a-0000-7000-8000-0000aaaa0003"
B1 = "block:01a2253a-0000-7000-8000-0000bbbb0001"
B2 = "block:01a2253a-0000-7000-8000-0000bbbb0002"
B3 = "block:01a2253a-0000-7000-8000-0000bbbb0003"
SHELL = "com.superlogical.terminal.shell"
TERMINAL = "com.superlogical.terminal"

# Process IDs for the fake process table: pid -> (ppid, name).
CLAUDE, HOOK_SH, CODEX_TUI, CODEX_TUI_2, DAEMON, DAEMON_ROOT = 500, 501, 600, 610, 700, 701

# The fake rex CLI: the same arguments the script passes, answered from a JSON
# world file. It logs each call so tests can check that nothing was written.
FAKE_REX = r'''
import json, os, sys
world_path, calls_path = os.environ["FAKE_REX_WORLD"], os.environ["FAKE_REX_CALLS"]
args = sys.argv[1:]
with open(calls_path, "a") as f:
	f.write(json.dumps(args) + "\n")
world = json.load(open(world_path))

def fail(message):
	print("Error: " + message, file=sys.stderr)
	sys.exit(1)

def save():
	json.dump(world, open(world_path, "w"))

if world.get("down"):
	fail("no Rex server is running")
if args[:1] != ["--autostart=false"]:
	fail("expected --autostart=false first")
args = args[1:]

def session_for(target):
	for s in world["sessions"]:
		if s["session_id"] == target:
			return s
		for w in s["windows"]:
			for b in w["blocks"]:
				if b["block_id"] == target:
					return s
	fail("session target %r not found: no open block has ID %r" % (target, target))

def block_in(session, block_id):
	for w in session["windows"]:
		for b in w["blocks"]:
			if b["block_id"] == block_id:
				return w, b
	fail("block target %r not found" % block_id)

def view(s):
	return {"revision": 1, "session_id": s["session_id"], "label": s["label"], "windows": [
		{"window_id": w["window_id"], "label": w["label"], "layers": [{"kind": "tiled", "blocks": [
			{k: b[k] for k in ("block_id", "label", "flavor", "creator_name")} for b in w["blocks"]]}]}
		for w in s["windows"]]}

def option(name):
	return args[args.index(name) + 1] if name in args else None

if args[:2] == ["ls", "--json"]:
	print(json.dumps({"sessions": [{"session_id": s["session_id"], "label": s["label"]} for s in world["sessions"]]}))
elif args[:2] == ["api", "call"]:
	rest = args[2:]
	scope = None
	if rest[:1] == ["-s"]:
		scope, rest = rest[1], rest[2:]
	method = rest[0]
	params = json.loads(rest[1]) if len(rest) > 1 else {}
	s = session_for(scope or params.get("session_id"))
	if method == "session.view":
		print(json.dumps(view(s)))
	elif method == "session.set_block_label":
		w, b = block_in(s, params["block_id"])
		label = params.get("label", "").strip()
		b["label"] = label or "Block " + b["block_id"][-8:]
		save()
		print(json.dumps({"revision": 2}))
	elif method == "session.set_window_label":
		w = next((w for w in s["windows"] if w["window_id"] == params["window_id"]), None)
		if w is None:
			fail("window not found")
		label = params.get("label", "").strip()
		w["label"] = label or "Window " + w["window_id"][-8:]
		save()
		print(json.dumps({"revision": 2}))
	else:
		fail("unknown method " + method)
elif args[:2] == ["block", "call"]:
	s = session_for(option("-s"))
	w, b = block_in(s, option("-b"))
	method = [a for a in args[2:] if a not in (option("-s"), option("-b"), "-s", "-b")][0]
	if method == "process":
		print(json.dumps({"foreground": b.get("foreground")}))
	elif method == "program_status":
		print(json.dumps({"records": b.get("status") or []}))
	else:
		fail("unknown block method " + method)
elif args[:1] == ["capture"]:
	s = session_for(option("-s"))
	w, b = block_in(s, option("-b"))
	print(b.get("screen") or "")
else:
	fail("unknown command %r" % args)
'''


def block(block_id, label="shell", foreground=None, screen="", status=None):
	return {"block_id": block_id, "label": label, "flavor": SHELL, "creator_name": TERMINAL,
		"foreground": foreground, "screen": screen, "status": status or []}


def claude_fg(cwd):
	return {"pid": CLAUDE, "name": "2.1.332", "argv0": "/usr/local/bin/claude", "cwd": cwd}


def codex_fg(pid, cwd):
	return {"pid": pid, "name": "node", "argv0": "node", "script": "/opt/npm/codex/bin/codex.js", "cwd": cwd}


def stamp(seconds):
	return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(seconds)) + ".123456Z"


class RexAutonameTest(unittest.TestCase):
	def setUp(self):
		self.tmp = tempfile.TemporaryDirectory()
		root = Path(self.tmp.name)
		self.state = root / "state"
		self.world_path = root / "world.json"
		self.calls_path = root / "calls.jsonl"
		fake = root / "rex"
		fake.write_text("#!" + sys.executable + "\n" + FAKE_REX)
		fake.chmod(0o755)
		# A folder that is one of several numbered checkouts, and one that isn't.
		self.app0 = root / "work" / "app0"
		(root / "work" / "app1").mkdir(parents=True)
		self.app0.mkdir()
		self.plain = root / "plain"
		self.plain.mkdir()
		self.world = {"sessions": [
			{"session_id": S1, "label": "work", "windows": [
				{"window_id": W1, "label": "Window aaaa0001", "blocks": [
					block(B1, foreground=claude_fg(str(self.plain)))]},
				{"window_id": W2, "label": "Window aaaa0002", "blocks": [
					block(B2, foreground=codex_fg(CODEX_TUI, str(self.app0)))]}]},
			{"session_id": S2, "label": "other", "windows": [
				{"window_id": W3, "label": "Window aaaa0003", "blocks": [
					block(B3, foreground=codex_fg(CODEX_TUI_2, str(self.plain)))]}]}]}
		self.write_world()
		self.processes = {
			CLAUDE: (400, "2.1.332"), HOOK_SH: (CLAUDE, "sh"), 400: (300, "-zsh"), 300: (200, "login"),
			200: (1, "rex"), DAEMON_ROOT: (1, "codex"), DAEMON: (DAEMON_ROOT, "codex"),
			CODEX_TUI: (400, "node"), os.getpid(): (HOOK_SH, "Python")}
		self.jobs = []
		env = {"REX_BIN": str(fake), "FAKE_REX_WORLD": str(self.world_path),
			"FAKE_REX_CALLS": str(self.calls_path), "REX_BLOCK": B1}
		self.patches = [
			patch.dict(os.environ, env),
			patch.object(m, "STATE", self.state),
			# The fake rex starts a Python interpreter per call: allow for a busy machine.
			patch.object(m, "REX_TIMEOUT", 30),
			patch.object(m, "_processes", self.processes),
			patch.object(m, "spawn_worker", self.jobs.append),
			patch.object(m, "ask_model", self.fake_model),
			patch("os.getppid", return_value=HOOK_SH),
		]
		for p in self.patches:
			p.start()
		os.environ.pop("HC_TERMINAL_ID", None)
		os.environ.pop("HERDR_AUTONAME_OFF", None)
		self.reply = "google login"
		self.state.mkdir()

	def tearDown(self):
		for p in reversed(self.patches):
			p.stop()
		self.tmp.cleanup()

	# ---- helpers ----

	def fake_model(self, prompt):
		self.prompts = getattr(self, "prompts", []) + [prompt]
		return (self.reply, None)

	def write_world(self):
		self.world_path.write_text(json.dumps(self.world))

	def read_world(self):
		return json.loads(self.world_path.read_text())

	def label(self, target):
		for s in self.read_world()["sessions"]:
			for w in s["windows"]:
				if w["window_id"] == target:
					return w["label"]
				for b in w["blocks"]:
					if b["block_id"] == target:
						return b["label"]

	def set_label(self, target, label):
		self.world = self.read_world()
		for s in self.world["sessions"]:
			for w in s["windows"]:
				if w["window_id"] == target:
					w["label"] = label
				for b in w["blocks"]:
					if b["block_id"] == target:
						b["label"] = label
		self.write_world()

	def calls(self):
		if not self.calls_path.exists():
			return []
		return [json.loads(l) for l in self.calls_path.read_text().splitlines()]

	def writes(self):
		return [c for c in self.calls() if any("set_" in a for a in c)]

	def log(self):
		path = self.state / "log.jsonl"
		return [json.loads(l) for l in path.read_text().splitlines()] if path.exists() else []

	def hook(self, harness="claude", **data):
		data.setdefault("session_id", "chat-1")
		data.setdefault("hook_event_name", "UserPromptSubmit")
		with patch("sys.stdin", io.StringIO(json.dumps(data))):
			m.hook(harness)

	def work(self, job):
		self.world = self.read_world()
		with patch("sys.stdin", io.StringIO(json.dumps(job))):
			m.work()

	def first_message(self, prompt="fix the google sign in redirect", harness="claude", **data):
		before = len(self.jobs)
		self.hook(harness, prompt=prompt, **data)
		self.assertEqual(len(self.jobs), before + 1, self.log())
		self.work(self.jobs[-1])
		return self.jobs[-1]

	# ---- Claude and Pi: REX_BLOCK ----

	def test_first_message_names_pane_and_tab(self):
		job = self.first_message(cwd=str(self.plain))
		self.assertEqual(job["backend"], "rex")
		self.assertEqual(job["block"], B1)
		self.assertEqual(self.label(B1), "google login")
		self.assertEqual(self.label(W1), "google login")
		entry = self.log()[-1]
		self.assertEqual(entry["event"], "named")
		self.assertEqual(entry["backend"], "rex")
		self.assertEqual(entry["window"], W1)
		self.assertEqual(entry["pane"], "renamed from 'shell'")
		self.assertEqual(entry["outcome"], "renamed from 'Window aaaa0001'")
		self.assertEqual(json.loads((self.state / "rex-panes.json").read_text()),
			{B1: {"name": "google login", "before": "shell"}})
		self.assertEqual(json.loads((self.state / "rex-tabs.json").read_text()), {W1: "google login"})

	def test_numbered_checkout_prefixes_the_tab(self):
		self.first_message(cwd=str(self.app0))
		self.assertEqual(self.label(W1), "app0 - google login")
		self.assertEqual(self.label(B1), "google login")

	def test_cwd_falls_back_to_the_foreground_folder(self):
		self.set_label(B1, "shell")
		self.world["sessions"][0]["windows"][0]["blocks"][0]["foreground"]["cwd"] = str(self.app0)
		self.write_world()
		self.first_message()
		self.assertEqual(self.label(W1), "app0 - google login")

	def test_only_the_first_message_counts(self):
		self.first_message()
		self.hook(prompt="now the logout page")
		self.assertEqual(len(self.jobs), 1)

	def test_no_task_lets_the_next_message_try(self):
		self.reply = None
		self.first_message(prompt="hi")
		self.assertEqual(self.label(B1), "shell")
		self.assertEqual(self.writes(), [])
		self.reply = "invoice pdf"
		self.first_message(prompt="the invoice pdf is blank")
		self.assertEqual(self.label(B1), "invoice pdf")

	def test_hand_named_pane_and_tab_are_kept(self):
		self.set_label(B1, "my server")
		self.set_label(W1, "release work")
		self.first_message()
		self.assertEqual(self.label(B1), "my server")
		self.assertEqual(self.label(W1), "release work")
		entry = self.log()[-1]
		self.assertEqual(entry["pane"], "kept manual name 'my server'")
		self.assertEqual(entry["outcome"], "kept manual name 'release work'")
		self.assertEqual(self.writes(), [])

	def test_placeholder_tabs_are_renamed(self):
		for placeholder, cwd in (("", self.plain), ("3", self.plain), ("3 -", self.plain),
				("app0 -", self.app0), ("app0", self.app0), ("Window aaaa0001", self.plain)):
			with self.subTest(placeholder=placeholder):
				(self.state / "rex-tabs.json").unlink(missing_ok=True)
				self.set_label(W1, placeholder)
				self.hook(prompt="fix the google sign in redirect", session_id=f"chat-{placeholder!r}",
					cwd=str(cwd))
				self.work(self.jobs[-1])
				self.assertTrue(self.label(W1).endswith("google login"), self.label(W1))

	def test_default_pane_labels_count_as_unnamed(self):
		for default in ("shell", "Shell", "Block bbbb0001", ""):
			with self.subTest(default=default):
				(self.state / "rex-panes.json").unlink(missing_ok=True)
				self.set_label(B1, default)
				self.hook(prompt="fix the google sign in redirect", session_id=f"chat-{default!r}")
				self.work(self.jobs[-1])
				self.assertEqual(self.label(B1), "google login")

	def test_names_this_script_gave_follow_the_newest_chat(self):
		self.first_message()
		self.reply = "flaky tests"
		self.hook(hook_event_name="SessionStart", source="clear", session_id="chat-2")
		self.first_message(prompt="the checkout tests fail on ci", session_id="chat-2")
		self.assertEqual(self.label(B1), "flaky tests")
		self.assertEqual(self.label(W1), "flaky tests")
		# The pane still remembers the label it had before the first name.
		self.assertEqual(json.loads((self.state / "rex-panes.json").read_text())[B1]["before"], "shell")

	def test_a_name_typed_after_ours_wins(self):
		self.first_message()
		# Mitch renames the pane (shift+cmd+n) and the tab (f2).
		self.set_label(B1, "auth work")
		self.set_label(W1, "auth")
		self.reply = "flaky tests"
		self.first_message(prompt="the checkout tests fail on ci", session_id="chat-2")
		self.assertEqual(self.label(B1), "auth work")
		self.assertEqual(self.label(W1), "auth")

	def test_clearing_a_typed_name_brings_names_back(self):
		self.set_label(B1, "auth work")
		self.set_label(W1, "auth")
		self.first_message()
		self.assertEqual(self.label(W1), "auth")
		# Rename with an empty name: Rex gives back an ID-based default.
		self.set_label(B1, "Block bbbb0001")
		self.set_label(W1, "Window aaaa0001")
		self.first_message(prompt="the checkout tests fail on ci", session_id="chat-2")
		self.assertEqual(self.label(B1), "google login")
		self.assertEqual(self.label(W1), "google login")

	def test_new_chat_restores_the_pane_label(self):
		self.first_message()
		self.hook(hook_event_name="SessionStart", source="clear", session_id="chat-2")
		self.assertEqual(self.label(B1), "shell")
		# The tab keeps its name until the next chat's first message.
		self.assertEqual(self.label(W1), "google login")
		self.assertNotIn(B1, json.loads((self.state / "rex-panes.json").read_text()))
		self.assertEqual(self.log()[-1]["event"], "pane restored")

	def test_resume_restores_nothing(self):
		self.first_message()
		self.hook(hook_event_name="SessionStart", source="resume", session_id="chat-1")
		self.assertEqual(self.label(B1), "google login")
		# And the resumed chat's next message names nothing.
		self.hook(prompt="keep going with the redirect", session_id="chat-1")
		self.assertEqual(len(self.jobs), 1)

	def test_session_end_restores_the_pane_label(self):
		self.first_message()
		self.hook(hook_event_name="SessionEnd", reason="prompt_input_exit")
		self.assertEqual(self.label(B1), "shell")
		self.assertEqual(self.label(W1), "google login")

	def test_session_end_keeps_a_typed_pane_name(self):
		self.first_message()
		self.set_label(B1, "auth work")
		self.hook(hook_event_name="SessionEnd", reason="other")
		self.assertEqual(self.label(B1), "auth work")

	def test_session_start_without_our_label_makes_no_rex_calls(self):
		self.hook(hook_event_name="SessionStart", source="startup")
		self.assertEqual(self.calls(), [])

	def test_nested_agent_does_not_rename(self):
		# A `claude -p` from a tool call: its parent is not the pane's foreground.
		self.processes[899] = (CLAUDE, "zsh")
		self.processes[900] = (899, "2.1.332")
		self.processes[901] = (900, "sh")
		with patch("os.getppid", return_value=901):
			self.hook(prompt="summarize this file")
		self.assertEqual(self.jobs, [])
		self.assertEqual(self.writes(), [])

	def test_sub_agents_are_skipped(self):
		self.hook(prompt="look around", agent_id="agent-1")
		with patch.dict(os.environ, {"PI_SUBAGENT": "1"}):
			self.hook("pi", prompt="look around", session_id="pi-1")
		self.assertEqual(self.jobs, [])

	def test_pane_moved_before_the_worker_ran(self):
		self.hook(prompt="fix the google sign in redirect", cwd=str(self.plain))
		# The pane moves to the Codex pane's tab before the model answers.
		windows = self.world["sessions"][0]["windows"]
		windows[1]["blocks"].append(windows[0]["blocks"].pop())
		windows[1]["label"] = "Window aaaa0002"
		self.write_world()
		self.work(self.jobs[-1])
		self.assertEqual(self.label(W2), "google login")
		self.assertEqual(self.log()[-1]["window"], W2)

	def test_closed_pane(self):
		self.hook(prompt="fix the google sign in redirect")
		self.world["sessions"][0]["windows"][0]["blocks"] = []
		self.write_world()
		self.work(self.jobs[-1])
		self.assertEqual(self.log()[-1]["outcome"], "pane gone")

	def test_state_forgets_closed_panes_and_tabs(self):
		(self.state / "rex-panes.json").write_text(json.dumps({"block:gone": {"name": "x", "before": "shell"}}))
		(self.state / "rex-tabs.json").write_text(json.dumps({"window:gone": "x"}))
		self.first_message()
		self.assertEqual(list(json.loads((self.state / "rex-panes.json").read_text())), [B1])
		self.assertEqual(list(json.loads((self.state / "rex-tabs.json").read_text())), [W1])

	def test_off_switch(self):
		with patch.dict(os.environ, {"HERDR_AUTONAME_OFF": "1"}):
			self.hook(prompt="fix the google sign in redirect")
		self.assertEqual(self.jobs, [])

	# ---- Codex: hooks in the app-server daemon ----

	def codex_hook(self, prompt, cwd, **env):
		self.processes[os.getpid()] = (DAEMON, "Python")
		with patch("os.getppid", return_value=DAEMON), patch.dict(os.environ, env):
			if "REX_BLOCK" not in env:
				os.environ.pop("REX_BLOCK", None)
			self.hook("codex", prompt=prompt, cwd=cwd, session_id="codex-1")
		self.assertEqual(len(self.jobs), 1, self.log())
		self.assertIsNone(self.jobs[-1]["backend"])
		self.work(self.jobs[-1])

	def test_codex_pane_found_by_its_screen(self):
		prompt = "the webhook double charges customers on retry"
		self.world["sessions"][0]["windows"][1]["blocks"][0]["screen"] = (
			"› the webhook double charges\n  customers on retry\n\n• Working (3s • esc to interrupt)")
		self.write_world()
		self.codex_hook(prompt, str(self.app0))
		self.assertEqual(self.label(B2), "google login")
		self.assertEqual(self.label(W2), "app0 - google login")
		self.assertEqual(self.label(B3), "shell")
		self.assertEqual(self.label(W3), "Window aaaa0003")
		self.assertEqual(self.log()[-1]["block"], B2)
		self.assertEqual(self.log()[-1]["found_by"], "screen")

	def test_codex_screen_hits_in_two_panes_pick_the_folder(self):
		prompt = "the webhook double charges customers on retry"
		for s, w in ((0, 1), (1, 0)):
			self.world["sessions"][s]["windows"][w]["blocks"][0]["screen"] = "› " + prompt
		self.write_world()
		self.codex_hook(prompt, str(self.plain))
		self.assertEqual(self.label(B3), "google login")
		self.assertEqual(self.label(B2), "shell")

	def test_codex_pasted_prompt_falls_back_to_recent_status_in_that_folder(self):
		now = time.time()
		self.world["sessions"][0]["windows"][1]["blocks"][0]["screen"] = "› [Pasted Content 4120 chars]"
		self.world["sessions"][0]["windows"][1]["blocks"][0]["status"] = [
			{"state": "working", "app": "codex", "updated_at": stamp(now + 1)}]
		self.write_world()
		self.codex_hook("a long pasted spec\n" * 50, str(self.app0))
		self.assertEqual(self.label(B2), "google login")
		self.assertEqual(self.log()[-1]["found_by"], "status")

	def test_codex_unsure_names_nothing(self):
		now = time.time()
		# Two Codex panes in one folder, both working, prompt not on screen.
		self.world["sessions"][1]["windows"][0]["blocks"][0]["foreground"]["cwd"] = str(self.app0)
		for s, w in ((0, 1), (1, 0)):
			self.world["sessions"][s]["windows"][w]["blocks"][0]["status"] = [
				{"state": "working", "updated_at": stamp(now + 1)}]
		self.write_world()
		self.codex_hook("a long pasted spec", str(self.app0))
		self.assertEqual(self.writes(), [])
		self.assertEqual(self.log()[-1]["event"], "pane not found")

	def test_codex_stale_status_is_not_recent(self):
		self.world["sessions"][0]["windows"][1]["blocks"][0]["status"] = [
			{"state": "idle", "updated_at": stamp(time.time() - 600)}]
		self.write_world()
		self.codex_hook("a long pasted spec", str(self.app0))
		self.assertEqual(self.writes(), [])

	def test_codex_daemon_with_an_inherited_rex_block(self):
		# A daemon first started from a Rex pane may carry that pane's REX_BLOCK.
		prompt = "the webhook double charges customers on retry"
		self.world["sessions"][0]["windows"][1]["blocks"][0]["screen"] = "› " + prompt
		self.write_world()
		self.codex_hook(prompt, str(self.app0), REX_BLOCK=B1)
		self.assertEqual(self.label(B2), "google login")
		self.assertEqual(self.label(B1), "shell")

	def test_nested_codex_exec_in_a_claude_pane_is_skipped(self):
		# A cross-review `codex exec` runs hooks inside the Claude pane.
		self.processes[799] = (CLAUDE, "zsh")
		self.processes[800] = (799, "codex")
		self.processes[os.getpid()] = (800, "Python")
		with patch("os.getppid", return_value=800):
			self.hook("codex", prompt="review this diff", session_id="exec-1")
		self.assertEqual(self.jobs, [])

	def test_codex_with_rex_down_and_no_herdr(self):
		self.world["down"] = True
		self.write_world()
		self.processes[DAEMON] = (DAEMON_ROOT, "codex")
		self.processes[os.getpid()] = (DAEMON, "Python")
		del self.processes[200]  # no rex server process either
		with patch("os.getppid", return_value=DAEMON):
			os.environ.pop("REX_BLOCK", None)
			self.hook("codex", prompt="the webhook double charges", cwd=str(self.app0), session_id="c-2")
		self.assertEqual(self.jobs, [])
		self.processes[200] = (1, "rex")
		with patch("os.getppid", return_value=DAEMON):
			self.hook("codex", prompt="the webhook double charges", cwd=str(self.app0), session_id="c-3")
		self.work(self.jobs[-1])
		self.assertEqual(self.log()[-1]["event"], "pane not found")

	# ---- Herdr keeps working ----

	def test_herdr_terminal_still_uses_herdr(self):
		os.environ.pop("REX_BLOCK", None)
		info = {"address": "t17j", "labels": {"herdr.tab": "tb1"}, "foreground": {"pid": CLAUDE, "cwd": str(self.app0)}}
		with patch.dict(os.environ, {"HC_TERMINAL_ID": "t17j"}), \
				patch.object(m, "terminal_info", return_value=info), \
				patch.object(m, "set_label") as set_label, \
				patch.object(m, "rename_tab", return_value="renamed from ''") as rename_tab:
			self.hook(prompt="fix the google sign in redirect")
			self.assertEqual(self.jobs[-1]["backend"], "herdr")
			self.work(self.jobs[-1])
		set_label.assert_called_once_with("t17j", "google login")
		rename_tab.assert_called_once_with("tb1", "app0 - google login", "app0")
		entry = self.log()[-1]
		self.assertEqual({k: entry[k] for k in ("terminal", "tab", "outcome")},
			{"terminal": "t17j", "tab": "tb1", "outcome": "renamed from ''"})
		self.assertNotIn("backend", entry)
		self.assertEqual(self.calls(), [])

	def test_herdr_inside_a_rex_pane_uses_herdr(self):
		# The legacy Herdr TUI in a Rex pane: Rex's foreground is herdr, not the agent.
		self.world["sessions"][0]["windows"][0]["blocks"][0]["foreground"] = {"pid": 450, "name": "herdr"}
		self.write_world()
		info = {"address": "t1", "labels": {"herdr.tab": "tb1"}, "foreground": {"pid": CLAUDE}}
		with patch.dict(os.environ, {"HC_TERMINAL_ID": "t1"}), \
				patch.object(m, "terminal_info", return_value=info):
			self.hook(prompt="fix the google sign in redirect")
		self.assertEqual(self.jobs[-1]["backend"], "herdr")

	def test_herdr_codex_pane_found_when_rex_has_none(self):
		os.environ.pop("REX_BLOCK", None)
		prompt = "the webhook double charges customers on retry"
		listed = {"terminals": [{"address": "t9", "state": "live", "labels": {"herdr.tab": "tb9"},
			"status": {"app": "codex"}, "foreground": {"cwd": str(self.app0)}}]}

		class Screen:
			stdout = "› " + prompt

		self.processes[42] = (1, "herdr-core")
		with patch.object(m, "rpc", return_value=listed), \
				patch.object(m, "run", side_effect=lambda args, **kw: Screen() if args[1:2] == ["read"] else m.subprocess.run(args, capture_output=True, text=True, **kw)), \
				patch.object(m, "set_label") as set_label, \
				patch.object(m, "rename_tab", return_value="unchanged"):
			self.processes[os.getpid()] = (DAEMON, "Python")
			with patch("os.getppid", return_value=DAEMON):
				self.hook("codex", prompt=prompt, cwd=str(self.app0), session_id="codex-h")
			self.work(self.jobs[-1])
		set_label.assert_called_once_with("t9", "google login")
		self.assertEqual(self.writes(), [])

	# ---- try and status ----

	def test_try_reports_rex_decisions_and_changes_nothing(self):
		self.set_label(W1, "release work")
		out = io.StringIO()
		with contextlib.redirect_stdout(out):
			m.try_name(["--cwd", str(self.app0), "fix", "the", "google", "sign", "in"])
		result = json.loads(out.getvalue())
		self.assertEqual(result["task"], "google login")
		self.assertEqual(result["tab"], "app0 - google login")
		self.assertEqual(result["rex"]["pane"], "would rename")
		self.assertEqual(result["rex"]["pane_label"], "shell")
		self.assertEqual(result["rex"]["tab"], "kept manual name 'release work'")
		self.assertEqual(self.writes(), [])

	def test_try_outside_rex_is_unchanged(self):
		os.environ.pop("REX_BLOCK", None)
		out = io.StringIO()
		with contextlib.redirect_stdout(out):
			m.try_name(["--cwd", str(self.plain), "fix", "the", "google", "sign", "in"])
		self.assertEqual(json.loads(out.getvalue()), {"task": "google login", "checkout": None, "tab": "google login"})

	def test_status_describes_this_pane(self):
		self.first_message()
		self.set_label(W1, "auth")
		out = io.StringIO()
		with contextlib.redirect_stdout(out):
			m.status()
		first = out.getvalue().splitlines()[0]
		self.assertIn("'google login' (set by autoname, was 'shell')", first)
		self.assertIn("'auth' (named by hand)", first)
		self.assertIn('"event": "named"', out.getvalue())

	def test_debug_log_says_why_a_hook_did_nothing(self):
		(self.state / "debug").touch()
		self.processes[899] = (CLAUDE, "zsh")
		self.processes[900] = (899, "2.1.332")
		with patch("os.getppid", return_value=900):
			self.hook(prompt="summarize this file", session_id="nested")
		self.assertEqual(self.log()[-1]["reason"], "not the Rex pane's foreground agent")
		self.assertEqual(self.log()[-1]["block"], B1)


class InstallHooksTest(unittest.TestCase):
	def test_claude_gets_session_end_and_codex_does_not(self):
		with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, {"HOME": home}), \
				contextlib.redirect_stdout(io.StringIO()):
			(Path(home) / ".claude").mkdir()
			(Path(home) / ".codex").mkdir()
			other = {"type": "command", "command": "other-hook"}
			(Path(home) / ".claude/settings.json").write_text(json.dumps(
				{"hooks": {"SessionEnd": [{"hooks": [other]}]}, "theme": "dark"}))
			m.edit_hooks(True)
			m.edit_hooks(True)
			claude = json.loads((Path(home) / ".claude/settings.json").read_text())
			codex = json.loads((Path(home) / ".codex/hooks.json").read_text())
			command = '"$HOME/.local/bin/herdr-app-autoname" hook claude'
			for event in ("SessionStart", "UserPromptSubmit", "SessionEnd"):
				ours = [h for g in claude["hooks"][event] for h in g["hooks"] if h["command"] == command]
				self.assertEqual(len(ours), 1, event)
			self.assertEqual(sorted(codex["hooks"]), ["SessionStart", "UserPromptSubmit"])
			m.edit_hooks(False)
			claude = json.loads((Path(home) / ".claude/settings.json").read_text())
			self.assertEqual(claude, {"hooks": {"SessionEnd": [{"hooks": [other]}]}, "theme": "dark"})
			self.assertEqual(json.loads((Path(home) / ".codex/hooks.json").read_text()), {"hooks": {}})


class PureTest(unittest.TestCase):
	def test_rfc3339(self):
		self.assertEqual(m.rfc3339("1970-01-01T00:01:00Z"), 60)
		self.assertAlmostEqual(m.rfc3339("1970-01-01T00:01:00.5Z"), 60.5)
		self.assertEqual(m.rfc3339("1970-01-01T01:01:00+01:00"), 60)
		self.assertEqual(m.rfc3339("1970-01-01T00:00:00-00:01"), 60)
		self.assertIsNone(m.rfc3339("yesterday"))
		self.assertIsNone(m.rfc3339(None))

	def test_is_codex(self):
		self.assertTrue(m.is_codex({"name": "codex", "path": "/x/codex"}))
		self.assertTrue(m.is_codex({"name": "node", "script": "/npm/codex/bin/codex.js"}))
		self.assertFalse(m.is_codex({"name": "node", "script": "/npm/pi/dist/cli.js"}))
		self.assertFalse(m.is_codex({"name": "2.1.332", "argv0": "claude"}))
		self.assertFalse(m.is_codex(None))

	def test_default_labels(self):
		self.assertTrue(m.default_block_label("shell", B1, SHELL))
		self.assertTrue(m.default_block_label("Block bbbb0001", B1, SHELL))
		self.assertFalse(m.default_block_label("Block bbbb0002", B1, SHELL))
		self.assertFalse(m.default_block_label("Tests", B1, SHELL))
		self.assertTrue(m.rex_placeholder("Window aaaa0001", None, W1))
		self.assertFalse(m.rex_placeholder("Window aaaa0002", None, W1))
		self.assertFalse(m.rex_placeholder("Logs", None, W1))


if __name__ == "__main__":
	unittest.main()
