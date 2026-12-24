import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("rebuild", Path(__file__).with_name("rebuild-shortcuts.py"))
rebuild = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rebuild)

REPORT = '<testsuites><testsuite name="codex-tui">{}</testsuite></testsuites>'


class RebuildTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.home = Path(self.temporary.name).resolve()
        self.root = self.home / ".local/share/codex-shortcuts"
        self.attempt = self.root / "builds/1.1.0-test"
        (self.attempt / "source/codex-rs/target/nextest/local").mkdir(parents=True)
        self.patch = self.home / "shortcuts.patch"
        self.patch.write_text("tested patch")
        (self.attempt / "customizations.patch").write_text("tested patch")
        (self.attempt / "attempt.json").write_text(json.dumps({"version": "1.1.0"}))
        self.binary = self.attempt / "candidate/codex"
        self.binary.parent.mkdir(parents=True)
        self.binary.write_text("gated build")
        for mock in (patch.object(rebuild.updater, "PATCH", self.patch),
                     patch.object(rebuild.shutil, "which", return_value="/bin/tool")):
            mock.start()
            self.addCleanup(mock.stop)

    def report(self, *failed):
        cases = "".join(f'<testcase name="{name}"><failure/></testcase>' for name in failed)
        (self.attempt / "source/codex-rs/target/nextest/local/junit.xml").write_text(REPORT.format(cases))

    def suite(self, *outcomes):
        """Fake each nextest run in turn: (exit status, tests its report lists as failed)."""
        outcomes = iter(outcomes)
        def run(command, **kwargs):
            status, failed = next(outcomes)
            self.report(*failed)
            return subprocess.CompletedProcess(command, status)
        return patch.object(rebuild.subprocess, "run", side_effect=run)

    def gate_record(self, **changes):
        record = {"version": "1.1.0", "patch_sha256": hashlib.sha256(b"tested patch").hexdigest(),
                  "binary_sha256": hashlib.sha256(b"gated build").hexdigest(), **changes}
        (self.attempt / "gate.json").write_text(json.dumps(record))

    def test_build_keeps_only_this_attempts_binary(self):
        self.gate_record()
        def compile_cli(command, cwd, env):
            target = Path(env["CARGO_TARGET_DIR"])
            self.assertEqual(env["CARGO_INCREMENTAL"], "0")
            self.assertEqual(target.parent, self.root)
            if command[1] == "build":
                self.assertIn("--release", command)
                (target / "release").mkdir()
                (target / "release/codex").write_text("new build")
                (target / "release/unused").write_text("dependency")
        with patch.dict(os.environ, CARGO_INCREMENTAL="1"), patch.object(rebuild, "run", side_effect=compile_cli):
            rebuild.build(self.attempt, self.root)
        self.assertEqual(self.binary.read_text(), "new build")
        self.assertFalse((self.attempt / "gate.json").exists())
        self.assertEqual(list(self.root.glob("cargo-*")), [])

    def test_failed_build_clears_scratch_and_stale_candidate_but_keeps_source_and_releases(self):
        self.gate_record()
        release = self.root / "releases/working"
        release.mkdir(parents=True)
        with patch.object(rebuild, "run", side_effect=subprocess.CalledProcessError(1, "cargo")) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                rebuild.build(self.attempt, self.root)
        self.assertFalse(Path(run.call_args.kwargs["env"]["CARGO_TARGET_DIR"]).exists())
        self.assertFalse(self.binary.exists())
        self.assertFalse((self.attempt / "gate.json").exists())
        self.assertTrue((self.attempt / "source").is_dir())
        self.assertTrue(release.is_dir())

    def test_porting_cleans_up_even_on_interrupt(self):
        with patch.object(Path, "home", return_value=self.home), \
                patch.object(rebuild.sys, "argv", ["script", "shortcut-tests", str(self.attempt)]), \
                patch.object(rebuild, "tui_tests", side_effect=KeyboardInterrupt) as tests:
            with self.assertRaises(KeyboardInterrupt):
                rebuild.main()
        self.assertFalse(Path(tests.call_args.args[1]["CARGO_TARGET_DIR"]).exists())

    def test_rebuild_never_follows_a_candidate_directory_into_a_release(self):
        release = self.root / "releases/working/bin"
        release.parent.mkdir(parents=True)
        self.binary.parent.rename(release)
        self.binary.parent.symlink_to(release)
        with self.assertRaisesRegex(RuntimeError, "symlink"):
            rebuild.build(self.attempt, self.root)
        self.assertEqual((release / "codex").read_text(), "gated build")

    def test_concurrent_rebuild_leaves_active_step_alone(self):
        with (self.root / "rebuild.lock").open("a") as lock, \
                patch.object(Path, "home", return_value=self.home), \
                patch.object(rebuild.sys, "argv", ["script", "build", str(self.attempt)]), \
                patch.object(rebuild, "run") as run:
            rebuild.fcntl.flock(lock, rebuild.fcntl.LOCK_EX)
            self.assertEqual(rebuild.main(), 1)
            run.assert_not_called()
        self.assertTrue(self.binary.exists())

    def test_gate_reruns_load_failures_alone_and_records_the_build(self):
        with self.suite((0, []), (100, ["a::slow", "b::flaky"]), (0, [])) as nextest, \
                patch.object(rebuild, "run") as run:
            rebuild.gate(self.attempt, self.root)
        rerun = nextest.call_args_list[2].args[0]
        self.assertEqual(rerun[-4:], ["--test-threads", "1", "-E", "test(=a::slow) | test(=b::flaky)"])
        self.assertEqual(run.call_count, 3)
        debug = run.call_args_list[0]
        self.assertEqual(debug.args[0], ["cargo", "build", "-p", "codex-cli"])
        target = debug.kwargs["env"]["CARGO_TARGET_DIR"]
        self.assertEqual({call.kwargs["env"]["CARGO_TARGET_DIR"] for call in nextest.call_args_list}, {target})
        self.assertFalse(Path(target).exists())
        record = json.loads((self.attempt / "gate.json").read_text())
        self.assertEqual(record["binary_sha256"], hashlib.sha256(b"gated build").hexdigest())

    def test_gate_refuses_tests_that_fail_alone(self):
        self.gate_record()
        with self.suite((0, []), (100, ["a::broken"]), (100, ["a::broken"])), patch.object(rebuild, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "a::broken"):
                rebuild.gate(self.attempt, self.root)
        self.assertEqual(run.call_count, 1)
        self.assertFalse(Path(run.call_args.kwargs["env"]["CARGO_TARGET_DIR"]).exists())
        self.assertTrue(self.binary.is_file())
        self.assertFalse((self.attempt / "gate.json").exists())

    def test_gate_stops_at_failing_shortcut_tests(self):
        with self.suite((100, ["personal_shortcuts::cycle"])) as nextest, patch.object(rebuild, "run"):
            with self.assertRaisesRegex(RuntimeError, "personal shortcut"):
                rebuild.gate(self.attempt, self.root)
        self.assertEqual(nextest.call_count, 1)
        self.assertFalse((self.attempt / "gate.json").exists())

    def test_install_refuses_builds_the_gate_did_not_pass(self):
        with patch.object(rebuild.updater, "installed_package", return_value=("1.1.0", self.home)), \
                patch.object(rebuild.installer, "install") as install:
            with self.assertRaisesRegex(RuntimeError, "not passed the gate"):
                rebuild.install(self.attempt, self.root, self.home)
            self.gate_record(binary_sha256="another build")
            with self.assertRaisesRegex(RuntimeError, "binary changed"):
                rebuild.install(self.attempt, self.root, self.home)
            self.gate_record(patch_sha256="another patch")
            with self.assertRaisesRegex(RuntimeError, "patch changed"):
                rebuild.install(self.attempt, self.root, self.home)
            install.assert_not_called()

    def test_install_refuses_after_npm_moves_on(self):
        self.gate_record()
        with patch.object(rebuild.updater, "installed_package", return_value=("1.2.0", self.home)), \
                patch.object(rebuild.installer, "install") as install:
            with self.assertRaisesRegex(RuntimeError, "1.2.0"):
                rebuild.install(self.attempt, self.root, self.home)
        install.assert_not_called()

    def test_install_installs_the_gated_build_and_checks_its_health(self):
        self.gate_record()
        with patch.object(rebuild.updater, "installed_package", return_value=("1.1.0", self.home)), \
                patch.object(rebuild.updater, "npm_installation", return_value=("/node/bin/npm", {})), \
                patch.object(rebuild.installer, "install") as install, patch.object(rebuild, "run") as run:
            rebuild.install(self.attempt, self.root, self.home)
        install.assert_called_once_with(self.binary, self.attempt / "vendor", self.home,
                                        patch_hash=hashlib.sha256(b"tested patch").hexdigest())
        self.assertEqual(run.call_args.args[0][-1], rebuild.SCRIPTS / "check-shortcuts.py")
        self.assertFalse(self.binary.exists())

    def test_failed_health_check_keeps_candidate_for_retry(self):
        self.gate_record()
        with patch.object(rebuild.updater, "installed_package", return_value=("1.1.0", self.home)), \
                patch.object(rebuild.updater, "npm_installation", return_value=("/node/bin/npm", {})), \
                patch.object(rebuild.installer, "install"), \
                patch.object(rebuild, "run", side_effect=subprocess.CalledProcessError(1, "check")):
            with self.assertRaises(subprocess.CalledProcessError):
                rebuild.install(self.attempt, self.root, self.home)
        self.assertTrue(self.binary.is_file())

    def test_prepare_stops_for_porting_when_the_patch_no_longer_applies(self):
        vendor = self.home / "vendor"
        vendor.mkdir()
        def run(args, cwd=None, env=None):
            if args[:3] == ["git", "apply", "--check"]:
                raise subprocess.CalledProcessError(1, args)
        with patch.object(rebuild.updater, "installed_package", return_value=("1.2.0", vendor)), \
                patch.object(rebuild, "run", side_effect=run):
            self.assertEqual(rebuild.prepare(self.root), 2)
        attempt = next((self.root / "builds").glob("1.2.0-*"))
        self.assertFalse((attempt / "customizations.patch").exists())


if __name__ == "__main__":
    unittest.main()
