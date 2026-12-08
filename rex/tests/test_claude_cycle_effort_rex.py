"""Tests for rex/bin/claude-cycle-effort-rex, the Claude Code effort stepper.

The script runs for real against a fake `rex` (REX_BIN) that draws a Claude Code
screen and model picker from a state file and records every key it is sent.

Run: python3 -B -m unittest discover -s rex/tests -p 'test_*.py' -v
"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "claude-cycle-effort-rex"
BLOCK = "block:01a2253b-d22f-7cf4-8f84-a88340fbba36"
SESSION = "session:01a2253b-d22f-7c63-8593-0a6685cbf4fe"

FAKE_REX = textwrap.dedent('''\
	import json, os, sys

	STATE = os.environ["FAKE_REX_STATE"]
	NAMES = {"low": "Low", "medium": "Medium", "high": "High", "xhigh": "xHigh", "max": "Max", "ultracode": "Ultracode"}

	def load():
		with open(STATE) as f:
			return json.load(f)

	def save(state):
		with open(STATE, "w") as f:
			json.dump(state, f)

	def rows(state):
		return state["zoomed_rows"] if state["zoomed"] else state["rows"]

	def screen(state):
		lines = []
		if state["picker"] is not None:
			lines += [
				"─" * 40,
				"  Select model",
				"  Your pick is the default for new sessions.",
				"",
				"    1.  Default (recommended)  Opus 5.5",
				"  ❯ 5.  Haiku 5.5%s            Fastest" % ("" if state["cursor_off_active"] else " ✔"),
				"",
			]
			if rows(state) >= state["effort_row_needs"]:
				lines += ["  ◐ %s effort ←/→ to adjust" % NAMES[state["picker"]], ""]
			lines += ["  s to use this session only · Enter to save · Esc to cancel"]
		else:
			level = "" if state["no_effort"] else " · " + state["level"]
			lines += [
				"❯ " + state["draft"],
				"─" * 40,
				"   ·  rex · Haiku" + level,
				"  ⏵⏵ auto mode on (shift+tab to cycle) · ← for agents",
			]
		height = rows(state)
		visible = [""] * max(0, height - len(lines)) + lines[-height:]
		# Scrollback above the screen, holding an old picker that must not be read.
		history = ["  Select model", "  ◐ Max effort ←/→ to adjust", "❯ 1.  Opus ✔"] * 3
		return "\\n".join(history + visible) + "\\n"

	def press(state, key):
		state["keys"].append(key)
		levels = state["levels"]
		if state["picker"] is None:
			if key == "alt+e" and state["picker_opens"]:
				state["picker"] = state["level"]
		elif key == "escape":
			state["picker"] = None
		elif key in ("right", "left"):
			i = levels.index(state["picker"]) + (1 if key == "right" else -1)
			if state["wraps"]:
				i %= len(levels)
			state["picker"] = levels[max(0, min(i, len(levels) - 1))]
		elif key in ("s", "enter"):
			state["level"] = state["picker"]
			state["picker"] = None
		if key == state["replace_after"]:
			state["pid"] += 1

	def main(argv):
		state = load()
		words, i = [], 0
		while i < len(argv):
			if argv[i] in ("-s", "-b"):
				state["calls"].append(argv[i] + " " + argv[i + 1])
				i += 2
			else:
				words.append(argv[i])
				i += 1
		out = ""
		if words[:2] == ["block", "call"] and words[2] == "process":
			fg = {"pid": state["pid"], "name": "2.1.332", "argv0": "claude"} if state["claude"] else {"pid": 7, "name": "zsh", "argv0": "-zsh"}
			out = json.dumps({"last_exit": None, "foreground": fg})
		elif words[:2] == ["block", "call"] and words[2] == "size":
			out = json.dumps({"columns": 120, "rows": rows(state)})
		elif words[0] == "capture":
			out = screen(state)
		elif words[0] == "send-key":
			for key in words[1:]:
				press(state, key)
		elif words[0] == "zoom":
			state["zoomed"] = "--on" in words
			state["zooms"].append("on" if state["zoomed"] else "off")
		elif words[:3] == ["api", "call", "session.view"]:
			zoomed = state["block"] if state["zoomed"] else None
			out = json.dumps({"windows": [{"window_id": "w", "zoomed_block_id": zoomed, "tiled_zoomed_block_id": zoomed}]})
		else:
			sys.exit("fake rex: unexpected " + " ".join(argv))
		save(state)
		sys.stdout.write(out)

	main(sys.argv[1:])
''')


class StepperTest(unittest.TestCase):
	def setUp(self):
		directory = tempfile.TemporaryDirectory()
		self.addCleanup(directory.cleanup)
		self.dir = Path(directory.name)
		self.rex = self.dir / "rex"
		self.rex.write_text("#!" + sys.executable + "\n" + FAKE_REX, encoding="utf-8")
		self.rex.chmod(0o755)
		self.state_path = self.dir / "state.json"

	def run_stepper(self, *extra, **state):
		initial = {
			"block": BLOCK, "claude": True, "pid": 100, "level": "medium", "draft": "keep this draft",
			"levels": ["low", "medium", "high", "xhigh", "max"], "wraps": False,
			"picker": None, "picker_opens": True, "no_effort": False, "cursor_off_active": False,
			"rows": 40, "zoomed": False, "zoomed_rows": 50, "effort_row_needs": 0,
			"replace_after": None, "keys": [], "calls": [], "zooms": [],
		}
		initial.update(state)
		self.state_path.write_text(json.dumps(initial))
		env = {
			"HOME": os.environ.get("HOME", ""), "TMPDIR": str(self.dir),
			# Rex runs actions with this PATH.
			"PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
			"REX_BIN": str(self.rex), "FAKE_REX_STATE": str(self.state_path),
		}
		result = subprocess.run([str(SCRIPT), "--block", BLOCK, "--session", SESSION, *extra],
			env=env, capture_output=True, text=True, timeout=60)
		self.state = json.loads(self.state_path.read_text())
		return result

	def assertNoLock(self):
		self.assertEqual(list(self.dir.glob("*.lock")), [])

	def test_one_step_confirms_for_this_session_only(self):
		result = self.run_stepper()
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertIn("effort: medium -> high", result.stdout)
		self.assertEqual(self.state["keys"], ["alt+e", "right", "s"])
		self.assertEqual(self.state["level"], "high")
		self.assertEqual(self.state["draft"], "keep this draft")
		# Every call names the block's session; a full block ID only resolves there.
		self.assertTrue(self.state["calls"])
		self.assertTrue(all(call in ("-s " + SESSION, "-b " + BLOCK) for call in self.state["calls"]))
		self.assertNoLock()

	def test_scope_default_saves_with_enter(self):
		result = self.run_stepper("--scope", "default")
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertEqual(self.state["keys"], ["alt+e", "right", "enter"])

	def test_top_level_steps_back_down_to_the_lowest(self):
		result = self.run_stepper(level="max")
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertIn("effort: max -> low", result.stdout)
		self.assertEqual(self.state["keys"], ["alt+e", "right"] + ["left"] * 5 + ["s"])
		self.assertEqual(self.state["level"], "low")

	def test_a_picker_that_wraps_needs_one_step(self):
		result = self.run_stepper(level="max", wraps=True)
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertEqual(self.state["keys"], ["alt+e", "right", "s"])
		self.assertEqual(self.state["level"], "low")

	def test_ultracode_is_stepped_over_unless_allowed(self):
		levels = ["low", "medium", "high", "xhigh", "max", "ultracode"]
		result = self.run_stepper(level="max", levels=levels)
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertEqual(self.state["level"], "low")
		result = self.run_stepper("--allow-ultracode", level="max", levels=levels)
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertEqual(self.state["level"], "ultracode")

	def test_nothing_is_sent_when_it_does_not_apply(self):
		for label, state in (
			("not claude", {"claude": False}),
			("picker already open", {"picker": "high"}),
			("model without effort", {"no_effort": True}),
		):
			with self.subTest(label):
				result = self.run_stepper(**state)
				self.assertEqual(result.returncode, 2, result.stderr)
				self.assertEqual(self.state["keys"], [])
				self.assertNoLock()

	def test_a_picker_that_never_opens_is_escaped(self):
		result = self.run_stepper("--timeout", "300", picker_opens=False)
		self.assertEqual(result.returncode, 2)
		self.assertEqual(self.state["keys"], ["alt+e", "escape"])

	def test_cursor_off_the_running_model_never_confirms(self):
		result = self.run_stepper(cursor_off_active=True)
		self.assertEqual(result.returncode, 2)
		self.assertEqual(self.state["keys"], ["alt+e", "escape"])
		self.assertEqual(self.state["level"], "medium")
		self.assertIsNone(self.state["picker"])

	def test_short_block_is_zoomed_for_the_picker_and_restored(self):
		result = self.run_stepper(rows=12, effort_row_needs=30)
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertEqual(self.state["keys"], ["alt+e", "escape", "alt+e", "right", "s"])
		self.assertEqual(self.state["zooms"], ["on", "off"])
		self.assertEqual(self.state["level"], "high")

	def test_short_block_that_stays_short_changes_nothing(self):
		result = self.run_stepper(rows=12, zoomed_rows=14, effort_row_needs=30)
		self.assertEqual(result.returncode, 2)
		self.assertEqual(self.state["keys"], ["alt+e", "escape", "alt+e", "escape"])
		self.assertEqual(self.state["zooms"], ["on", "off"])
		self.assertEqual(self.state["level"], "medium")

	def test_an_existing_zoom_is_left_alone(self):
		result = self.run_stepper(rows=12, zoomed=True, zoomed_rows=12, effort_row_needs=30)
		self.assertEqual(result.returncode, 2)
		self.assertEqual(self.state["zooms"], [])
		self.assertTrue(self.state["zoomed"])
		self.assertEqual(self.state["keys"], ["alt+e", "escape"])

	def test_no_zoom_flag(self):
		result = self.run_stepper("--no-zoom", rows=12, effort_row_needs=30)
		self.assertEqual(result.returncode, 2)
		self.assertEqual(self.state["zooms"], [])

	def test_a_replaced_agent_gets_no_confirm_and_no_stray_escape(self):
		result = self.run_stepper(replace_after="right")
		self.assertEqual(result.returncode, 2)
		self.assertIn("changed agent", result.stderr)
		self.assertEqual(self.state["keys"], ["alt+e", "right"])
		self.assertNoLock()

	def test_bad_arguments(self):
		for args in ([], ["--block", "shell"], ["--block", BLOCK, "--scope", "forever"], ["--bogus"]):
			with self.subTest(args=args):
				result = subprocess.run([str(SCRIPT), *args], capture_output=True, text=True, timeout=10,
					env={"PATH": "/usr/bin:/bin", "REX_BIN": str(self.rex), "TMPDIR": str(self.dir)})
				self.assertEqual(result.returncode, 4)


if __name__ == "__main__":
	unittest.main()
