"""Tests for ~/.config/rex/modules/status.lua (agent status alerts).

Run: python3 -B -m unittest discover -s rex/tests -p 'test_status.py' -v

Claude Code, Codex and Pi report their state to Rex themselves (OSC 7501), so
there is no reporting script to test; only the alert action is ours. The test
runs the module under `rex do` with rex.action and rex.client replaced, so it
never changes a setting. REX_STATUS_MODULE picks another module file.
"""

import json
import os
from pathlib import Path
import shutil
import subprocess
import unittest

STATUS_LUA = Path(os.environ.get("REX_STATUS_MODULE") or Path.home() / ".config/rex/modules/status.lua")
SETTING = "client.setting.notifications.activity."


def rex_bin():
	for candidate in (os.environ.get("REX_BIN"), shutil.which("rex"),
			str(Path.home() / "Library/Application Support/com.superlogical.rex/RexServer"
				/ "Versions/Current/Rex Server.app/Contents/MacOS/rex")):
		if candidate and os.access(candidate, os.X_OK):
			return candidate
	return None


SCRIPT = """
local calls, defs = {}, {}
local function define(t) defs[t.name] = t end
local function queue(name, args) calls[#calls + 1] = { name = name, args = args or {} } end
rex.action = define
rex.client = { queue = queue }
-- Stop before the module loads unless both stand-ins are really in place.
assert(rex.action == define and rex.client.queue == queue, "could not replace rex.action and rex.client")
assert(loadfile(MODULE))()
local action = assert(defs.apply_alert_settings, "apply_alert_settings is not defined")
action.run({}, {})
return { title = action.title, calls = calls }
"""


@unittest.skipUnless(rex_bin() and STATUS_LUA.exists(), "needs the rex CLI and modules/status.lua")
class ApplyAlertSettingsTest(unittest.TestCase):
	def run_action(self):
		script = SCRIPT.replace("MODULE", json.dumps(str(STATUS_LUA)))
		result = subprocess.run([rex_bin(), "do", "-"], input=script, capture_output=True, text=True, timeout=20)
		self.assertEqual(result.returncode, 0, result.stderr)
		return json.loads(result.stdout)

	def test_title(self):
		self.assertEqual(self.run_action()["title"], "Apply Herdr-style Alerts")

	def test_queues_herdr_style_settings(self):
		got = self.run_action()["calls"]
		self.assertTrue(all(c["name"].startswith(SETTING) for c in got))
		calls = {c["name"][len(SETTING):]: c["args"] for c in got}
		self.assertEqual(len(calls), len(got), "a setting is queued twice")
		self.assertEqual(calls["status_blocked"], {"tabs": True, "notifications": True, "sound": True})
		for state in ("status_done", "status_working", "status_error"):
			self.assertEqual(calls[state], {"tabs": True, "notifications": False, "sound": False}, state)
		for master in ("tab_activity", "system_notifications", "sounds"):
			self.assertEqual(calls[master], {"value": True}, master)

	def test_arguments_match_the_app(self):
		"""Every queued action and argument is one the connected Rex app offers."""
		listed = subprocess.run([rex_bin(), "client", "ls", "--json"], capture_output=True, text=True, timeout=10)
		apps = [c["client_id"] for c in json.loads(listed.stdout or "{}").get("clients", [])
			if (c.get("info") or {}).get("kind") == "app"]
		if not apps:
			self.skipTest("no Rex app connected")
		offered = subprocess.run([rex_bin(), "-C", apps[0], "actions", "--json"], capture_output=True, text=True, timeout=10)
		listing = json.loads(offered.stdout)
		actions = {a["name"]: a for a in (listing.get("actions") if isinstance(listing, dict) else listing)}
		for call in self.run_action()["calls"]:
			self.assertIn(call["name"], actions)
			properties = (actions[call["name"]].get("args") or {}).get("properties") or {}
			for key, value in call["args"].items():
				self.assertIn(key, properties, call["name"])
				self.assertEqual(properties[key].get("type"), "boolean", f"{call['name']} {key}")
				self.assertIsInstance(value, bool)


if __name__ == "__main__":
	unittest.main()
