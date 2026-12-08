"""Tests for rex/bin/rex-usage: the Herdr usage mod's rules, on a made-up home.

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
import time
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "rex-usage"
loader = importlib.machinery.SourceFileLoader("rex_usage", str(SCRIPT))
spec = importlib.util.spec_from_file_location("rex_usage", SCRIPT, loader=loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

NOW = 1800000000.0  # a fixed moment, so resets and ages are known
HOUR, DAY = 3600, 86400


def iso(ts):
	return time.strftime("%Y-%m-%dT%H:%M:%S+00:00", time.gmtime(ts))


def claude(five=None, week=None, fable=None, fetched=NOW - 60, host=None, style="windows"):
	"""A reading as herdr-usage writes it: five_hour/seven_day, or limits."""
	data = {"account": {"email": "x", "fetched_at": iso(fetched) if fetched else None}}
	if host:
		data["account"]["host"] = host
	if style == "windows":
		data["five_hour"] = five and {"utilization": five[0], "resets_at": iso(five[1])}
		data["seven_day"] = week and {"utilization": week[0], "resets_at": iso(week[1])}
		data["limits"] = []
	else:
		data["limits"] = []
		if five:
			data["limits"].append({"kind": "session", "percent": five[0], "resets_at": iso(five[1])})
		if week:
			data["limits"].append({"kind": "weekly_all", "percent": week[0], "resets_at": iso(week[1])})
	if fable:
		data["limits"].append({"kind": "weekly_scoped", "percent": fable[0], "resets_at": iso(fable[1]),
			"scope": {"model": {"display_name": "Fable"}}})
	return data


class Home:
	"""A made-up home with usage files in it."""

	def __init__(self, accounts, active=None, names=None, openai=None, antigravity=None):
		self.dir = tempfile.TemporaryDirectory()
		root = Path(self.dir.name)
		folder = root / ".claude" / "usage-accounts"
		folder.mkdir(parents=True)
		for email, data in accounts.items():
			(folder / f"{email}.json").write_text(json.dumps(data))
		if active:
			(folder / ".active").write_text(active + "\n")
		if names is not None:
			(folder / ".config.json").write_text(json.dumps({"names": names}))
		(folder / ".other.fetched").write_text("ignored")
		if openai is not None:
			agent = root / ".pi" / "agent"
			agent.mkdir(parents=True)
			(agent / "openai-usage-cache.json").write_text(json.dumps(openai))
		if antigravity is not None:
			agy = root / ".gemini" / "antigravity-cli"
			agy.mkdir(parents=True)
			(agy / "usage-cache.json").write_text(json.dumps(antigravity))
		self.path = str(root)

	def __enter__(self):
		return self

	def __exit__(self, *_):
		self.dir.cleanup()


class ParseTest(unittest.TestCase):
	def test_iso_stamps(self):
		self.assertEqual(m.epoch("2026-01-01T00:00:00Z"), 1767225600)
		self.assertEqual(m.epoch("2026-01-01T08:00:00+08:00"), 1767225600)
		self.assertAlmostEqual(m.epoch("2026-01-01T00:00:00.25+00:00"), 1767225600.25)
		self.assertEqual(m.epoch("2026-01-01T00:00:00.123456789Z"), 1767225600.123456789)
		self.assertIsNone(m.epoch("soon"))
		self.assertIsNone(m.epoch(None))

	def test_names_from_email(self):
		self.assertEqual(m.name_of("a@example.com", {"a@example.com": "work"}), "work")
		self.assertEqual(m.name_of("someone@gmail.com", {}), "someone")
		self.assertEqual(m.name_of("someone@corp.example.org", {}), "corp")


class WindowTest(unittest.TestCase):
	def test_before_reset_rounds(self):
		self.assertEqual(m.shown({"pct": 49.5, "reset": NOW + 10}, "week", NOW)["pct"], 50)
		self.assertEqual(m.shown({"pct": 12.4, "reset": NOW + 10}, "five", NOW)["pct"], 12)

	def test_past_reset_is_zero(self):
		s = m.shown({"pct": 90, "reset": NOW - 1}, "five", NOW)
		self.assertEqual((s["pct"], s["reset"], s["rolled"]), (0, None, True))
		s = m.shown({"pct": 90, "reset": NOW - 8 * DAY}, "week", NOW)
		self.assertEqual((s["pct"], s["rolled"]), (0, True))
		self.assertEqual(s["reset"], NOW - 8 * DAY + 14 * DAY)

	def test_levels_and_marks(self):
		fresh = lambda pct: m.shown({"pct": pct, "reset": NOW + DAY}, "week", NOW)
		self.assertEqual([m.level(fresh(p), False) for p in (49, 50, 79, 80)], ["green", "yellow", "yellow", "red"])
		self.assertEqual([m.mark(fresh(p)) for p in (49, 50, 80)], ["", "!", "!!"])

	def test_stale_dims_only_what_could_have_changed(self):
		low = m.shown({"pct": 20, "reset": NOW + DAY}, "week", NOW)
		high = m.shown({"pct": 85, "reset": NOW + DAY}, "week", NOW)
		rolled = m.shown({"pct": 85, "reset": NOW - 1}, "week", NOW)
		self.assertEqual(m.level(low, True), "dim")
		self.assertEqual(m.level(high, True), "red")
		self.assertEqual(m.level(rolled, True), "dim")


class RowsTest(unittest.TestCase):
	def test_order_active_then_named_then_the_rest_then_openai(self):
		accounts = {
			"zed@example.info": claude(week=(10, NOW + DAY)),
			"work@example.com": claude(week=(10, NOW + DAY)),
			"me@example.net": claude(week=(10, NOW + DAY)),
			"alpha@example.org": claude(week=(10, NOW + DAY)),
		}
		openai = {"rate_limit": {"primary_window": {"used_percent": 5, "reset_at": NOW + DAY,
			"limit_window_seconds": 7 * DAY, "reset_after_seconds": DAY}}}
		names = {"work@example.com": "work", "me@example.net": "personal", "listed@example.com": "listed"}
		with Home(accounts, active="me@example.net", names=names, openai=openai) as h:
			rows = m.rows(h.path, NOW)
		self.assertEqual([r["key"] for r in rows],
			["me@example.net", "work@example.com", "listed@example.com", "alpha@example.org", "zed@example.info", "openai"])
		self.assertEqual([r["name"] for r in rows], ["personal", "work", "listed", "example", "example", None])
		self.assertTrue(rows[0]["active"])
		# A listed account with no reading yet still shows.
		self.assertEqual(rows[2]["detail"], "7d —")
		self.assertIn("no reading yet", rows[2]["subtitle"])

	def test_active_shows_three_windows(self):
		week = NOW + 2 * DAY
		accounts = {"me@example.com": claude(five=(12, NOW + 2 * HOUR), week=(54, week), fable=(80, week))}
		with Home(accounts, active="me@example.com") as h:
			(row,) = m.rows(h.path, NOW)
		self.assertEqual([w["label"] for w in row["windows"]], ["5h", "7d", "fable"])
		self.assertEqual(row["detail"], "5h 12%  7d 54%!  fable 80%!!")
		self.assertEqual(row["title"], "Claude · example (here)")
		# Fable's week is the 7d one, so its reset isn't said twice.
		self.assertEqual(row["windows"][2]["reset"], "")
		self.assertEqual(row["subtitle"].count("resets"), 2)
		self.assertIn("read 1m ago", row["subtitle"])
		self.assertFalse(row["stale"])

	def test_antigravity_usage_row(self):
		agy = {
			"status": "SUCCESS",
			"fetched_at": iso(NOW - 60),
			"command": {
				"name": "usage",
				"data": {
					"groups": [
						{
							"name": "Gemini Models",
							"buckets": [
								{"id": "gemini-5h", "remaining_fraction": 0.85, "reset_time": iso(NOW + 2 * HOUR)},
								{"id": "gemini-weekly", "remaining_fraction": 0.45, "reset_time": iso(NOW + 3 * DAY)},
							],
						},
						{
							"name": "Claude and GPT models",
							"buckets": [
								{"id": "3p-weekly", "remaining_fraction": 1.0, "reset_time": "1970-01-01T00:00:00Z"},
							],
						},
					]
				},
			},
		}
		openai = {"rate_limit": {"primary_window": {"used_percent": 5, "reset_at": NOW + DAY,
			"limit_window_seconds": 7 * DAY, "reset_after_seconds": DAY}}}
		with Home({}, openai=openai, antigravity=agy) as h:
			rows = m.rows(h.path, NOW)
		self.assertEqual([r["key"] for r in rows], ["antigravity", "openai"])
		row = rows[0]
		self.assertEqual(row["key"], "antigravity")
		self.assertEqual(row["title"], "Antigravity · Gemini")
		self.assertEqual([w["label"] for w in row["windows"]], ["5h", "7d"])
		self.assertEqual(row["detail"], "5h 15%  7d 55%!")
		self.assertFalse(row["stale"])

	def test_limits_style_and_other_accounts(self):
		accounts = {
			"me@example.com": claude(week=(30, NOW + DAY), style="limits"),
			"old@example.org": claude(week=(85, NOW + DAY), fetched=NOW - 3 * DAY, host="box", style="limits"),
		}
		with Home(accounts, active="me@example.com") as h:
			rows = m.rows(h.path, NOW)
		self.assertEqual(rows[0]["detail"], "5h —  7d 30%  fable —")
		other = rows[1]
		self.assertEqual(other["detail"], "7d 85%!!")
		self.assertTrue(other["stale"])
		self.assertIn("read 3d ago, stale", other["subtitle"])
		self.assertIn("signed in on box", other["subtitle"])

	def test_window_past_its_reset(self):
		accounts = {"old@example.org": claude(week=(95, NOW - DAY), fetched=NOW - 2 * DAY)}
		with Home(accounts) as h:
			(row,) = m.rows(h.path, NOW)
		self.assertEqual(row["detail"], "7d 0%")
		self.assertIn("reset since it was read", row["subtitle"])
		self.assertEqual(row["windows"][0]["level"], "dim")

	def test_openai_windows_by_length(self):
		openai = {"rate_limit": {
			"primary_window": {"used_percent": 40, "reset_at": NOW + HOUR, "limit_window_seconds": 5 * HOUR, "reset_after_seconds": HOUR},
			"secondary_window": {"used_percent": 60, "reset_at": NOW + DAY, "limit_window_seconds": 7 * DAY, "reset_after_seconds": DAY - 120},
		}}
		with Home({}, openai=openai) as h:
			(row,) = m.rows(h.path, NOW)
		self.assertEqual(row["title"], "OpenAI")
		self.assertEqual(row["detail"], "7d 60%!")
		self.assertEqual(row["read_age"], "1m")

	def test_nothing_at_all(self):
		with Home({}) as h:
			self.assertEqual(m.rows(h.path, NOW), [])
			self.assertIn("No usage readings yet", m.table([], False))


class CommandTest(unittest.TestCase):
	def run_cli(self, *args, timeout=10):
		return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, timeout=timeout,
			env={**os.environ, "NO_COLOR": "1"})

	def test_json_and_table(self):
		accounts = {"me@example.com": claude(five=(12, NOW + HOUR), week=(54, NOW + DAY))}
		with Home(accounts, active="me@example.com") as h:
			out = self.run_cli("--json", "--home", h.path, "--now", str(NOW))
			table = self.run_cli("--home", h.path, "--now", str(NOW))
		self.assertEqual(out.returncode, 0, out.stderr)
		data = json.loads(out.stdout)
		self.assertEqual(data["now"], NOW)
		self.assertEqual(data["rows"][0]["windows"][1]["mark"], "!")
		self.assertEqual(table.returncode, 0, table.stderr)
		lines = table.stdout.splitlines()
		self.assertTrue(lines[0].startswith("Claude example *"))
		self.assertIn("54% !", lines[1])
		self.assertNotIn("\x1b[", table.stdout)

	def test_watch_redraws(self):
		with Home({"me@example.com": claude(week=(10, time.time() + DAY), fetched=time.time())}) as h:
			p = subprocess.Popen([sys.executable, str(SCRIPT), "--watch", "1", "--home", h.path],
				stdout=subprocess.PIPE, text=True, env={**os.environ, "NO_COLOR": "1"})
			time.sleep(1.6)
			p.terminate()
			out, _ = p.communicate(timeout=5)
		self.assertGreaterEqual(out.count("\x1b[H\x1b[2J"), 2)
		self.assertIn("every 1s", out)

	def test_bad_arguments(self):
		self.assertEqual(self.run_cli("--bogus").returncode, 2)
		self.assertEqual(self.run_cli("--now", "later").returncode, 2)


if __name__ == "__main__":
	unittest.main()
