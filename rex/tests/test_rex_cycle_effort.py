"""Tests for rex/bin/rex-cycle-effort, the Cmd+Shift+E router.

Ported from herdr/shortcuts/test_cycle_effort.py. Nothing here talks to Rex:
every subprocess call is a mock.

Run: python3 -B -m unittest discover -s rex/tests -p 'test_*.py' -v
"""

import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.dont_write_bytecode = True
SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "rex-cycle-effort"
loader = importlib.machinery.SourceFileLoader("rex_cycle_effort", str(SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
router = importlib.util.module_from_spec(spec)
loader.exec_module(router)

BLOCK = "block:01a2253b-df06-7b85-b916-a338e174b539"
SESSION = "session:01a2253b-d22f-7c63-8593-0a6685cbf4fe"
REX = "/bin/rex"

# Foreground processes as `rex block call process` reports them.
CLAUDE = {"pid": 26048, "name": "2.1.332", "path": "/v/claude/versions/2.1.332",
	"invoked_path": "/u/.local/bin/claude", "argv0": "claude"}
CODEX = {"pid": 31685, "name": "codex", "path": "/npm/vendor/bin/codex",
	"invoked_path": "/npm/vendor/bin/codex", "argv0": "/npm/vendor/bin/codex"}
PI = {"pid": 31694, "name": "node", "path": "/n/bin/node", "invoked_path": "/n/bin/node", "argv0": "pi"}
AGY = {"pid": 31700, "name": "agy", "path": "/u/.local/bin/agy",
	"invoked_path": "/u/.local/bin/agy", "argv0": "agy"}
SHELL = {"pid": 4860, "name": "zsh", "path": "/bin/zsh", "argv0": "-zsh"}


def process(foreground):
	return Mock(returncode=0, stdout=json.dumps({"last_exit": None, "foreground": foreground}))


def lookup(session=SESSION):
	return [REX, "block", "call", "-s", session, "-b", BLOCK, "process"]


class AgentKindTest(unittest.TestCase):
	def test_what_rex_reports_for_each_agent(self):
		for foreground, kind in (
			(CLAUDE, "claude"),
			({"name": "node", "argv0": "node", "script": "/opt/homebrew/bin/claude"}, "claude"),
			(CODEX, "codex"),
			({"name": "node", "argv0": "node", "script": "/x/@openai/codex/bin/codex.js"}, "codex"),
			(PI, "pi"),
			({"name": "bun", "argv0": "bun", "script": "/x/pi.mjs"}, "pi"),
			(AGY, "agy"),
			(SHELL, None),
			({"name": "node", "argv0": "npm run dev"}, None),
			({"name": "node", "argv0": "node", "script": "/x/cli.js"}, None),
			({}, None),
		):
			with self.subTest(foreground=foreground):
				self.assertEqual(router.agent_kind({"foreground": foreground}), kind)
		self.assertIsNone(router.agent_kind({}))


class EffortRoutingTest(unittest.TestCase):
	def setUp(self):
		directory = tempfile.TemporaryDirectory()
		self.addCleanup(directory.cleanup)
		pending = patch.object(router, "CODEX_CAPABILITIES_PATH", Path(directory.name) / "pending.json")
		pending.start()
		self.addCleanup(pending.stop)

	def test_native_harnesses_receive_only_the_key_in_the_captured_block(self):
		for foreground, key in ((PI, "alt+shift+e"), (CODEX, "alt+.")):
			with self.subTest(foreground=foreground["argv0"]):
				run = Mock(side_effect=[process(foreground), Mock(returncode=0)])
				router.cycle(BLOCK, SESSION, rex=REX, run=run)
				commands = [call.args[0] for call in run.call_args_list]
				self.assertEqual(commands[0], lookup())
				self.assertEqual(commands[-1], [REX, "send-key", "-s", SESSION, "-b", BLOCK, key])

	def test_claude_and_agy_use_their_adapters_and_shells_receive_no_input(self):
		for foreground in (CLAUDE, AGY, SHELL, {}):
			with self.subTest(foreground=foreground.get("argv0")):
				run = Mock(side_effect=[process(foreground), Mock(returncode=0)])
				router.cycle(BLOCK, SESSION, rex=REX, run=run)
				if foreground is CLAUDE:
					self.assertEqual(run.call_args.args[0], [
						str(Path.home() / ".local/bin/claude-cycle-effort-rex"), "--block", BLOCK, "--session", SESSION,
					])
					# The adapter finds the same rex, even under Rex's minimal PATH.
					self.assertEqual(run.call_args.kwargs["env"]["REX_BIN"], REX)
				elif foreground is AGY:
					self.assertEqual(run.call_args.args[0], [
						str(Path.home() / ".local/bin/agy-cycle-effort-rex"), "--block", BLOCK, "--session", SESSION,
					])
					self.assertEqual(run.call_args.kwargs["env"]["REX_BIN"], REX)
				else:
					self.assertEqual(run.call_count, 1)

	def test_without_a_session_no_scope_is_passed(self):
		run = Mock(side_effect=[process(PI), Mock(returncode=0)])
		router.cycle(BLOCK, None, rex=REX, run=run)
		self.assertEqual([call.args[0] for call in run.call_args_list], [
			[REX, "block", "call", "-b", BLOCK, "process"],
			[REX, "send-key", "-b", BLOCK, "alt+shift+e"],
		])

	def test_claude_noop_is_normal_but_real_failures_propagate(self):
		run = Mock(side_effect=[process(CLAUDE), Mock(returncode=2)])
		router.cycle(BLOCK, SESSION, rex=REX, run=run)
		run = Mock(side_effect=[process(AGY), Mock(returncode=2)])
		router.cycle(BLOCK, SESSION, rex=REX, run=run)
		run = Mock(side_effect=[process(CLAUDE), Mock(returncode=4)])
		with self.assertRaises(subprocess.CalledProcessError):
			router.cycle(BLOCK, SESSION, rex=REX, run=run)
		run = Mock(side_effect=[process(AGY), Mock(returncode=4)])
		with self.assertRaises(subprocess.CalledProcessError):
			router.cycle(BLOCK, SESSION, rex=REX, run=run)
		# A failed send-key to Codex or Pi is not a no-op.
		run = Mock(side_effect=[process(PI), Mock(returncode=1)])
		with self.assertRaises(subprocess.CalledProcessError):
			router.cycle(BLOCK, SESSION, rex=REX, run=run)

	def test_dry_run_reads_but_sends_nothing(self):
		for foreground, kind in ((CLAUDE, "claude"), (PI, "pi"), (AGY, "agy"), (SHELL, None)):
			with self.subTest(kind=kind):
				run = Mock(side_effect=[process(foreground)])
				result_kind, command = router.cycle(BLOCK, SESSION, dry_run=True, rex=REX, run=run)
				self.assertEqual(result_kind, kind)
				self.assertEqual(command is None, kind is None)
				self.assertEqual(run.call_count, 1)

	def test_lookup_failure_or_partial_block_never_sends_keys(self):
		run = Mock(side_effect=subprocess.CalledProcessError(1, "rex"))
		with self.assertRaises(subprocess.CalledProcessError):
			router.cycle(BLOCK, SESSION, rex=REX, run=run)
		self.assertEqual(run.call_count, 1)
		run = Mock(return_value=Mock(stdout="Error: block target not found"))
		with self.assertRaises(ValueError):
			router.cycle(BLOCK, SESSION, rex=REX, run=run)
		self.assertEqual(run.call_count, 1)
		# A label or ID suffix can resolve to another block between calls.
		run = Mock()
		for target in ("shell", "a88340fbba36", ""):
			with self.subTest(target=target), self.assertRaises(ValueError):
				router.cycle(target, SESSION, rex=REX, run=run)
		run.assert_not_called()


class CodexKeyTest(unittest.TestCase):
	def test_managed_process_and_replaced_binary(self):
		with tempfile.TemporaryDirectory() as directory:
			executable = Path(directory) / "codex"
			executable.write_text("tested executable")
			stat = executable.stat()
			manifest = Path(directory) / "capabilities.json"
			# Current records leave out st_dev; older ones lead with a stale one.
			for fingerprint in (
				[stat.st_ino, stat.st_size, stat.st_mtime_ns],
				[stat.st_dev + 1, stat.st_ino, stat.st_size, stat.st_mtime_ns],
			):
				with self.subTest(fields=len(fingerprint)):
					manifest.write_text(json.dumps({str(executable): {"fingerprint": fingerprint}}))
					info = {"foreground": {"pid": 123, "name": "codex", "path": str(executable), "invoked_path": str(executable)}}
					self.assertEqual(router.codex_effort_key(info, Mock(), manifest), "alt+shift+e")
			executable.write_text("replaced by a package update")
			self.assertEqual(router.codex_effort_key(info, Mock(stdout=str(executable) + "\n"), manifest), "alt+.")

	def test_ps_finds_the_executable_when_rex_gives_no_path(self):
		with tempfile.TemporaryDirectory() as directory:
			executable = Path(directory) / "codex"
			executable.write_text("tested executable")
			stat = executable.stat()
			manifest = Path(directory) / "capabilities.json"
			manifest.write_text(json.dumps({str(executable): {"fingerprint": [stat.st_ino, stat.st_size, stat.st_mtime_ns]}}))
			run = Mock(return_value=Mock(stdout=str(executable) + "\n"))
			self.assertEqual(router.codex_effort_key({"foreground": {"pid": 123, "name": "codex"}}, run, manifest), "alt+shift+e")
			self.assertEqual(run.call_args.args[0], ["/bin/ps", "-p", "123", "-o", "comm="])

	def test_stock_process_missing_corrupt_manifest_and_detection_failure(self):
		info = {"foreground": dict(CODEX)}
		with tempfile.TemporaryDirectory() as directory:
			manifest = Path(directory) / "capabilities.json"
			self.assertEqual(router.codex_effort_key(info, Mock(), manifest), "alt+.")
			manifest.write_text("not json")
			self.assertEqual(router.codex_effort_key(info, Mock(), manifest), "alt+.")
			manifest.write_text("[]")
			self.assertEqual(router.codex_effort_key(info, Mock(), manifest), "alt+.")
			manifest.write_text("{}")
			run = Mock(side_effect=subprocess.TimeoutExpired("ps", 5))
			self.assertEqual(router.codex_effort_key(info, run, manifest), "alt+.")
			run = Mock(return_value=Mock(stdout="/npm/vendor/bin/codex\n"))
			self.assertEqual(router.codex_effort_key(info, run, manifest), "alt+.")
			# A record for a file that is gone.
			manifest.write_text(json.dumps({"/npm/vendor/bin/codex": {"fingerprint": [1, 2, 3]}}))
			self.assertEqual(router.codex_effort_key(info, run, manifest), "alt+.")


class RexBinTest(unittest.TestCase):
	def test_resolution_order(self):
		with tempfile.TemporaryDirectory() as directory:
			rex = Path(directory) / "rex"
			rex.write_text("#!/bin/sh\n")
			rex.chmod(0o755)
			with patch.dict(os.environ, {"REX_BIN": "/explicit/rex", "REX_BIN_DIR": directory}):
				self.assertEqual(router.rex_bin(), "/explicit/rex")
			with patch.dict(os.environ, {"REX_BIN_DIR": directory}, clear=True):
				self.assertEqual(router.rex_bin(), str(rex))
			# Rex runs actions with PATH=/usr/bin:/bin:/usr/sbin:/sbin.
			with patch.dict(os.environ, {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}, clear=True):
				self.assertEqual(router.rex_bin(), str(router.REX_BUNDLE_BIN))
		self.assertIn("/Versions/Current/", str(router.REX_BUNDLE_BIN))


if __name__ == "__main__":
	unittest.main()
