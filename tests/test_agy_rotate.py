"""Tests for extras/hermes/agy-rotate.cmd. Runs it with a fake agy in a temp folder;
never touches real profiles or logins. Run: python tests/test_agy_rotate.py"""
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROTATE = Path(__file__).resolve().parent.parent / "extras" / "hermes" / "agy-rotate.cmd"

FAKE_AGY = r'''
import json, os, sys, time
from pathlib import Path
gem = Path(os.environ["USERPROFILE"]) / ".gemini" / "antigravity-cli"
token = json.loads((gem / "jetski-standalone-oauth-token").read_text())
print(token["id_token_email"], os.environ.get("SSH_CONNECTION"), sys.stdin.readline().strip(), sys.argv[1:])
sys.stdout.flush()
if os.environ.get("FAKE_AGY_LOG"):
    (gem / "log").mkdir(exist_ok=True)
    (gem / "log" / f"cli-{os.getpid()}.log").write_text(os.environ["FAKE_AGY_LOG"])
if os.environ.get("FAKE_AGY_HANG"):
    time.sleep(60)  # a stream-json worker stays up until hermes kills it
'''


@unittest.skipUnless(os.name == "nt", "agy-rotate.cmd is Windows-only")
class AgyRotateTest(unittest.TestCase):
    def setUp(self):
        self.work = Path(tempfile.mkdtemp(prefix="agy_rotate_test_"))
        self.base = self.work / "profiles"
        for name in ("p1", "p2", "p3"):
            (self.base / name).mkdir(parents=True)
            (self.base / name / ".auth_vault").write_text(json.dumps({"id_token_email": f"{name}@example.test"}))
        (self.work / "fake_agy.py").write_text(FAKE_AGY)
        (self.work / "fake_agy.cmd").write_text(f'@"{sys.executable}" -I "{self.work / "fake_agy.py"}" %*\n')
        self.tmp = self.work / "tmp"
        self.tmp.mkdir()
        self.source = self.work / "hermes-token"
        self.source.write_text('{"id_token_email":"hermes@example.test"}')

    def tearDown(self):
        subprocess.run(["cmd", "/c", "rmdir", "/s", "/q", str(self.work)], capture_output=True)

    def new_home(self):
        """A fresh private home, as hermes makes per client (one per retry): token hard-linked to hermes006's."""
        home = Path(tempfile.mkdtemp(prefix="hermes_agy_", dir=self.tmp)) / "home"
        gem = home / ".gemini" / "antigravity-cli"
        gem.mkdir(parents=True)
        os.link(self.source, gem / "jetski-standalone-oauth-token")
        return home

    def env(self, home, log="", hang=""):
        return dict(os.environ, AGY_ROTATE_PROFILES="p1, p2,p3", AGY_ROTATE_AGY=str(self.work / "fake_agy.cmd"),
                    AGY_ROTATE_PYTHON=sys.executable, MULTIGRAVITY_HOME=str(self.base), FAKE_AGY_LOG=log,
                    FAKE_AGY_HANG=hang, TEMP=str(self.tmp), TMP=str(self.tmp), USERPROFILE=str(home), HOME=str(home))

    def run_rotate(self, log="", home=None):
        out = subprocess.run([str(ROTATE), "--model", "m"], input="hello\n", capture_output=True, text=True,
                             env=self.env(home or self.new_home(), log))
        self.assertEqual(out.returncode, 0, out.stderr)
        return out.stdout

    def run_killed(self, log):
        """agy logs a quota error and hangs; hermes' watchdog then kills the whole tree."""
        proc = subprocess.Popen([str(ROTATE)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                env=self.env(self.new_home(), log, hang="1"))
        proc.stdout.readline()  # agy is running
        time.sleep(1.3)  # the plugin's watchdog waits 1 s, then polls every 0.3 s
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(proc.pid)], capture_output=True)
        proc.wait()

    def state(self):
        return json.loads((self.base / ".agy_rotate_state.json").read_text())

    def test_uses_first_profile_with_file_login_and_passes_io(self):
        out = self.run_rotate()
        self.assertIn("p1@example.test 127.0.0.1 0 127.0.0.1 0 hello ['--model', 'm']", out)
        self.assertEqual(self.source.read_text(), '{"id_token_email":"hermes@example.test"}', "hard-link source changed")

    def test_quota_error_rests_profile_until_reset(self):
        self.run_killed("E RESOURCE_EXHAUSTED (code 429): Individual quota reached. Resets in 2h0m0s.")
        self.assertIn("p2@example.test", self.run_rotate())
        self.assertAlmostEqual(self.state()["p1"], time.time() + 7200, delta=60)

    def test_ineligible_account_is_skipped(self):
        self.run_rotate(log="W server_oauth.go:259] Account ineligible: not eligible for Antigravity.")
        self.assertIn("p2@example.test", self.run_rotate())

    def test_busy_server_429_does_not_rest_profile(self):
        self.run_rotate(log="E RESOURCE_EXHAUSTED (code 429): capacity, retrying in 2s")
        self.assertIn("p1@example.test", self.run_rotate())

    def test_all_resting_uses_soonest_reset(self):
        now = time.time()
        (self.base / ".agy_rotate_state.json").write_text(json.dumps({"p1": now + 900, "p2": now + 60, "p3": now + 500}))
        self.assertIn("p2@example.test", self.run_rotate())

    def test_real_home_is_never_written(self):
        real = self.work / "realhome"
        real.mkdir()
        self.assertIn("p1@example.test", self.run_rotate(home=real))
        self.assertEqual(list(real.iterdir()), [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
