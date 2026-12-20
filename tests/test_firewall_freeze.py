import concurrent.futures
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "firewall.sh"


class FirewallFreezeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.data = root / "data"
        self.data.mkdir()
        (self.data / "firewall.enable").write_text("enabled\n")
        (self.data / "firewall.count").write_text("42\n")
        bak = self.data / "firewall_bak"
        bak.mkdir()
        (bak / ".done").write_text("backup\n")
        (bak / "changed.appop.example.OP").write_text("journal\n")
        self.log = root / "calls"
        # A sourced configuration is executable, not merely data.
        (self.data / "firewall.conf").write_text(
            'echo executed >> "$CALLS"\n'
            'TARGET_PACKAGES="com.qualcomm.qti.services.systemhelper"\n'
        )
        bindir = root / "bin"
        bindir.mkdir()
        for name in ("iptables", "ip6tables", "nft", "pm", "cmd", "dumpsys"):
            fake = bindir / name
            fake.write_text('#!/bin/sh\necho called >> "$CALLS"\nexit 0\n')
            fake.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), CALLS=str(self.log),
                        PATH=str(bindir) + os.pathsep + os.environ.get("PATH", ""))

    def snapshot(self):
        return {str(p.relative_to(self.data)): p.read_bytes()
                for p in self.data.rglob("*") if p.is_file()}

    def run_command(self, command):
        return subprocess.run(["/bin/sh", str(SCRIPT), command], env=self.env,
                              text=True, capture_output=True, timeout=5)

    def test_mutations_blocked_without_side_effects(self):
        before = self.snapshot()
        for command in ("enable", "disable", "apply", "clear", "guard"):
            with self.subTest(command=command):
                result = self.run_command(command)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("safety-blocked", result.stderr)
                self.assertEqual(self.snapshot(), before)
                self.assertFalse(self.log.exists())

    def test_read_only_and_unknown_status(self):
        before = self.snapshot()
        result = self.run_command("status")
        self.assertEqual(result.returncode, 0)
        for line in ("safety=blocked", "enabled=unknown", "rules=unknown", "marker=unknown",
                     "risk_shared_uid=unknown", "risk_network_interruption=unknown",
                     "existing_rules_removed=unknown"):
            self.assertIn(line, result.stdout.splitlines())
        result = self.run_command("config")
        self.assertEqual(result.returncode, 0)
        self.assertIn("config=unknown", result.stdout.splitlines())
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.log.exists())

    def test_mock_dual_stack_and_unknown_rules_never_touched(self):
        # The simulated backend owns independent v4/v6/nft state. The freeze
        # must not even query it: matching rules may belong to someone else.
        state = self.data / "mock_backend"
        state.mkdir()
        for name in ("ipv4", "ipv6", "nft"):
            (state / name).write_text("unknown owner: reject uid 10001\n")
        before = self.snapshot()
        for command in ("enable", "disable", "apply", "clear", "guard", "status", "config"):
            self.run_command(command)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.log.exists())

    def test_concurrent_requests_remain_blocked(self):
        before = self.snapshot()
        commands = ["enable", "disable", "apply", "clear", "guard"] * 8
        with concurrent.futures.ThreadPoolExecutor(max_workers=10) as pool:
            results = list(pool.map(self.run_command, commands))
        self.assertTrue(all(r.returncode != 0 and "safety-blocked" in r.stderr
                            for r in results))
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.log.exists())


if __name__ == "__main__":
    unittest.main()
