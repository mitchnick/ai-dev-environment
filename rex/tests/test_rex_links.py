"""Tests for rex/bin/rex-links, ported from herdr-openr's test_candidates.py.

Run: python3 -B -m unittest discover -s rex/tests -p 'test_*.py' -v
"""

import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "rex-links"
loader = importlib.machinery.SourceFileLoader("rex_links", str(SCRIPT))
spec = importlib.util.spec_from_file_location("rex_links", SCRIPT, loader=loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

SID = "11111111-2222-3333-4444-555555555555"


class UrlsTest(unittest.TestCase):
	def test_markdown_and_balanced_parentheses(self):
		text = "[docs](https://example.org/wiki/A_(B)) and <https://example.org/a?q=one&b=two>. "
		self.assertEqual(list(m.urls(text)), ["https://example.org/wiki/A_(B)", "https://example.org/a?q=one&b=two"])

	def test_trailing_punctuation_and_quotes(self):
		text = "'https://a.test/x'. (see https://b.test/y), {https://c.test/z}!"
		self.assertEqual(list(m.urls(text)), ["https://a.test/x", "https://b.test/y", "https://c.test/z"])

	def test_newest_first_and_once(self):
		# Herdr's order: the last mention anywhere comes first, each URL once.
		texts = ["https://a.test https://b.test", "https://b.test https://c.test"]
		self.assertEqual(m.newest_first(texts), ["https://c.test", "https://b.test", "https://a.test"])


class TranscriptTest(unittest.TestCase):
	def test_transcripts_exclude_user_tools_and_reasoning(self):
		rows = [
			{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "https://claude.test"}]}},
			{"type": "response_item", "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "https://codex.test"}]}},
			{"type": "PLANNER_RESPONSE", "source": "MODEL", "content": "See https://agy.test", "thinking": "https://agy-think.test"},
			{"type": "USER_INPUT", "source": "USER_EXPLICIT", "content": "https://agy-user.test"},
			{"type": "GENERIC", "source": "MODEL", "content": "https://agy-tool.test"},
			{"type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "https://private.test"}]}},
			{"type": "event_msg", "payload": {"type": "task_complete", "last_agent_message": "https://duplicate.test"}},
			{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "thinking", "thinking": "https://reasoning.test"}]}},
			{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "input": {"url": "https://tool.test"}}]}},
		]
		with tempfile.TemporaryDirectory() as d:
			p = Path(d) / "test.jsonl"
			p.write_text("\n".join(map(json.dumps, rows)) + '\n[1, 2]\n{"partial":')
			self.assertEqual(list(m.messages(p)), ["https://claude.test", "https://codex.test", "See https://agy.test"])

	def test_only_the_last_records(self):
		rows = [{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": f"https://{i}.test"}]}} for i in range(5)]
		with tempfile.TemporaryDirectory() as d:
			p = Path(d) / "test.jsonl"
			p.write_text("\n".join(map(json.dumps, rows)) + "\n")
			self.assertEqual(list(m.messages(p, limit=2)), ["https://3.test", "https://4.test"])

	def test_claude_session_resolution(self):
		with tempfile.TemporaryDirectory() as d, patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": d}):
			sessions = Path(d) / "sessions"
			sessions.mkdir()
			(sessions / "4242.json").write_text(json.dumps({"pid": 4242, "sessionId": SID, "cwd": "/tmp/demo.app"}))
			self.assertIsNone(m.claude_transcript(4242))
			fallback = Path(d) / "projects/-elsewhere" / f"{SID}.jsonl"
			fallback.parent.mkdir(parents=True)
			fallback.touch()
			self.assertEqual(m.claude_transcript(4242), fallback)
			exact = Path(d) / "projects/-tmp-demo-app" / f"{SID}.jsonl"
			exact.parent.mkdir(parents=True)
			exact.touch()
			self.assertEqual(m.claude_transcript(4242), exact)
			self.assertIsNone(m.claude_transcript(9999))
			(sessions / "4343.json").write_text(json.dumps({"pid": 4343, "sessionId": "../*", "cwd": "/tmp"}))
			self.assertIsNone(m.claude_transcript(4343))
			(sessions / "4444.json").write_text(json.dumps({"pid": 1, "sessionId": SID, "cwd": "/tmp/demo.app"}))
			self.assertIsNone(m.claude_transcript(4444))

	def test_codex_session_resolution(self):
		with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as other, patch.dict(os.environ, {"CODEX_HOME": d}):
			rollout = Path(d) / "sessions/2026/11/29" / f"rollout-2026-11-29T10-00-00-{SID}.jsonl"
			rollout.parent.mkdir(parents=True)
			rollout.touch()
			history = Path(d) / "history.jsonl"
			history.touch()
			outside = Path(other) / f"rollout-{SID}.jsonl"
			outside.touch()
			listing = "\n".join(["p4242", "f3", f"n{history}", "f4", f"n{outside}", "p4243", "f9", f"n{rollout}", ""])
			calls = []

			def fake_run(argv, **kwargs):
				calls.append(argv)
				return subprocess.CompletedProcess(argv, 0, stdout=listing, stderr="")

			with patch.object(m.subprocess, "run", fake_run):
				self.assertEqual(m.codex_transcript(4242), rollout)
			self.assertEqual(calls[0][1:], ["-p", "4242", "-g", "4242", "-Fn"])
			with patch.object(m.subprocess, "run", lambda argv, **kw: subprocess.CompletedProcess(argv, 1, stdout=f"p1\nn{history}\n", stderr="")):
				self.assertIsNone(m.codex_transcript(4242))

	def test_agy_session_resolution(self):
		with tempfile.TemporaryDirectory() as d, patch.dict(os.environ, {"AGY_HOME": d}):
			lock = Path(d) / "presence" / f"{SID}.lock"
			lock.parent.mkdir(parents=True)
			lock.touch()
			transcript = Path(d) / "brain" / SID / ".system_generated/logs/transcript.jsonl"
			transcript.parent.mkdir(parents=True)
			transcript.touch()
			listing = f"p4242\nf3\nn{lock}\n"
			with patch.object(m.subprocess, "run", lambda argv, **kw: subprocess.CompletedProcess(argv, 0, stdout=listing, stderr="")):
				self.assertEqual(m.agy_transcript(4242), transcript.resolve())


class AgentKindTest(unittest.TestCase):
	def test_rex_process_descriptions(self):
		home = str(Path.home())
		claude_native = {"pid": 1, "name": "2.1.332", "path": f"{home}/.local/share/claude/versions/2.1.332", "argv0": f"{home}/.local/bin/claude"}
		claude_bare = {"pid": 1, "name": "2.1.332", "path": f"{home}/.local/share/claude/versions/2.1.332"}
		claude_npm = {"pid": 1, "name": "node", "argv0": "node", "script": "/opt/lib/node_modules/@anthropic-ai/claude-code/cli.js"}
		codex_stock = {"pid": 1, "name": "node", "argv0": "node", "script": "/opt/lib/node_modules/@openai/codex/bin/codex.js"}
		codex_native = {"pid": 1, "name": "codex", "path": "/opt/codex/bin/codex", "argv0": "/opt/codex/bin/codex"}
		agy_native = {"pid": 1, "name": "agy", "path": f"{home}/.local/bin/agy", "argv0": "agy"}
		shell = {"pid": 1, "name": "zsh", "path": "/bin/zsh", "argv0": "-zsh"}
		self.assertEqual(m.agent_kind(claude_native), "claude")
		self.assertEqual(m.agent_kind(claude_bare), "claude")
		self.assertEqual(m.agent_kind(claude_npm), "claude")
		self.assertEqual(m.agent_kind(codex_stock), "codex")
		self.assertEqual(m.agent_kind(codex_native), "codex")
		self.assertEqual(m.agent_kind(agy_native), "agy")
		self.assertIsNone(m.agent_kind(shell))
		self.assertIsNone(m.agent_kind({}))
		self.assertIsNone(m.agent_kind(None))


class FindTest(unittest.TestCase):
	BLOCK = "block:01234567-89ab-cdef-0123-456789abcdef"

	def fake_rex(self, process, screen="", endpoint="unix:///tmp/rex.sock", host="h1", block_host="h1"):
		calls = []

		def rex(*args):
			calls.append(args)
			if args[:2] == ("block", "call"):
				return json.dumps(process)
			if args[0] == "whoami":
				return json.dumps({"endpoint": endpoint, "host_id": host})
			if args[:2] == ("block", "inspect"):
				return json.dumps({"block": {"block_id": self.BLOCK, "host_id": block_host}})
			if args[0] == "capture":
				return screen
			raise AssertionError(args)

		return rex, calls

	def test_transcript_when_the_agent_runs_here(self):
		rows = [{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "[PR](https://hidden.test/pr/1) then https://b.test"}]}}]
		with tempfile.TemporaryDirectory() as d:
			p = Path(d) / f"{SID}.jsonl"
			p.write_text("\n".join(map(json.dumps, rows)) + "\n")
			rex, calls = self.fake_rex({"foreground": {"pid": 77, "name": "claude", "argv0": "claude"}})
			with patch.object(m, "rex", rex), patch.object(m, "claude_transcript", lambda pid: p if pid == 77 else None):
				self.assertEqual(m.find(self.BLOCK), {"source": "transcript", "urls": ["https://b.test", "https://hidden.test/pr/1"]})
			self.assertEqual(calls[0], ("block", "call", "-s", self.BLOCK, "-b", self.BLOCK, "process"))
			self.assertFalse(any(c[0] == "capture" for c in calls))

	def test_screen_without_an_agent(self):
		screen = "\n".join(["https://old.test"] + ["filler"] * 5 + ["https://a.test https://b.test", ""])
		rex, calls = self.fake_rex({"foreground": {"pid": 5, "name": "zsh", "argv0": "-zsh"}}, screen)
		with patch.object(m, "rex", rex):
			self.assertEqual(m.find(self.BLOCK, history=3), {"source": "screen", "urls": ["https://b.test", "https://a.test"]})
			self.assertEqual(m.find(self.BLOCK, history=0)["urls"], ["https://b.test", "https://a.test", "https://old.test"])
		self.assertIn(("capture", "-s", self.BLOCK, "-b", self.BLOCK, "--trim", "--unwrap"), calls)
		self.assertFalse(any(c[0] == "whoami" for c in calls))

	def test_screen_when_the_agent_runs_elsewhere(self):
		claude = {"foreground": {"pid": 77, "name": "claude", "argv0": "claude"}}
		looked = []
		for options in ({"block_host": "h2"}, {"endpoint": "tcp://devbox:7000"}):
			rex, _ = self.fake_rex(claude, "https://screen.test\n", **options)
			with patch.object(m, "rex", rex), patch.object(m, "claude_transcript", lambda pid: looked.append(pid)):
				self.assertEqual(m.find(self.BLOCK), {"source": "screen", "urls": ["https://screen.test"]})
		self.assertEqual(looked, [])

	def test_screen_when_the_transcript_is_missing(self):
		rex, _ = self.fake_rex({"foreground": {"pid": 77, "script": "/x/codex.js", "name": "node"}}, "https://screen.test\n")
		with patch.object(m, "rex", rex), patch.object(m, "codex_transcript", lambda pid: None):
			self.assertEqual(m.find(self.BLOCK)["source"], "screen")


class RexBinTest(unittest.TestCase):
	def test_resolution_order(self):
		with patch.dict(os.environ, {"REX_BIN": "/custom/rex"}):
			self.assertEqual(m.rex_bin(), "/custom/rex")
		with patch.dict(os.environ, {"REX_BIN": ""}), patch.object(m.shutil, "which", lambda name: "/on/path/rex"):
			self.assertEqual(m.rex_bin(), "/on/path/rex")
		with patch.dict(os.environ, {"REX_BIN": ""}), patch.object(m.shutil, "which", lambda name: None):
			self.assertEqual(m.rex_bin(), str(Path.home() / m.REX_APP_BIN))
			self.assertIn("/Versions/Current/", m.rex_bin())

	def test_failures_carry_rex_message(self):
		failed = subprocess.CompletedProcess([], 1, stdout="", stderr="Error: block target not found\n")
		with patch.object(m.subprocess, "run", lambda *a, **kw: failed):
			with self.assertRaisesRegex(RuntimeError, "block target not found"):
				m.rex("capture", "-b", "x")


if __name__ == "__main__":
	unittest.main()
