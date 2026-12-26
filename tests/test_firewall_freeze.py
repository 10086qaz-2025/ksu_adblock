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

    def test_diagnose_reports_presence_without_reading_or_mutation(self):
        before = self.snapshot()
        result = self.run_command("diagnose")
        self.assertEqual(result.returncode, 0)
        for line in ("safety=blocked", "diagnosis=presence-only",
                     "legacy_marker=present", "legacy_config=present",
                     "legacy_backup=present", "effective_rules=unknown",
                     "rule_ownership=unknown", "restoration=unknown"):
            self.assertIn(line, result.stdout.splitlines())
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.log.exists())

    def test_diagnose_missing_directory_is_unknown(self):
        self.env["ADB_DATA"] = str(self.data / "missing")
        result = self.run_command("diagnose")
        self.assertEqual(result.returncode, 0)
        for line in ("legacy_marker=unknown", "legacy_config=unknown",
                     "legacy_backup=unknown"):
            self.assertIn(line, result.stdout.splitlines())
        self.assertFalse(self.log.exists())

    def test_diagnose_absence_and_dangling_symlink(self):
        (self.data / "firewall.enable").unlink()
        (self.data / "firewall.enable").symlink_to("missing-target")
        (self.data / "firewall.conf").unlink()
        result = self.run_command("diagnose")
        self.assertEqual(result.returncode, 0)
        self.assertIn("legacy_marker=present", result.stdout.splitlines())
        self.assertIn("legacy_config=not-observed", result.stdout.splitlines())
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


class FirewallUninstallRestoreTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.log = self.root / 'calls'
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        for name in ('iptables', 'ip6tables', 'nft', 'pm', 'cmd', 'dumpsys'):
            fake = self.bin / name
            fake.write_text('#!/bin/sh\necho "$0 $*" >> "$CALLS"\nexit 0\n')
            fake.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), CALLS=str(self.log),
                        PATH=str(self.bin) + os.pathsep + os.environ.get('PATH', ''))

    def run_command(self, command):
        return subprocess.run(['/bin/sh', str(SCRIPT), command], env=self.env,
                              text=True, capture_output=True, timeout=10)

    def test_no_backup_is_a_noop(self):
        result = self.run_command('uninstall-restore')
        self.assertEqual(result.returncode, 0)
        self.assertIn('no-verified-backup', result.stdout)
        self.assertFalse(self.log.exists())

    def test_verified_legacy_backup_restores_appops_and_component(self):
        bak = self.data / 'firewall_bak'
        bak.mkdir()
        (bak / '.done').write_text('old\n')
        (bak / 'pkgs.txt').write_text('test.app\n')
        (bak / 'appops.test.app').write_text('READ_PHONE_STATE: allow\n')
        (bak / 'state.test.app').write_text('enabled\n')
        (bak / 'changed.disable.test.app').touch()
        (self.data / 'firewall.enable').write_text('x\n')
        result = self.run_command('uninstall-restore')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('restored', result.stdout)
        calls = self.log.read_text()
        self.assertIn('appops set test.app READ_PHONE_STATE allow', calls)
        self.assertIn('pm enable --user 0 test.app', calls)
        self.assertFalse((self.data / 'firewall.enable').exists())

    def test_does_not_source_config_or_touch_rules(self):
        (self.data / 'firewall.conf').write_text('echo executed >> "$CALLS"\nTARGET_PACKAGES="x"\n')
        bak = self.data / 'firewall_bak'
        bak.mkdir()
        (bak / '.done').touch()
        (bak / 'pkgs.txt').write_text('test.app\n')
        (bak / 'appops.test.app').write_text('READ_PHONE_STATE: allow\n')
        (bak / 'state.test.app').write_text('enabled\n')
        result = self.run_command('uninstall-restore')
        self.assertEqual(result.returncode, 0)
        calls = self.log.read_text() if self.log.exists() else ''
        self.assertNotIn('executed', calls)
        self.assertNotIn('iptables', calls)
        self.assertNotIn('nft', calls)

    def test_unreadable_appops_keeps_marker_and_fails(self):
        bak = self.data / 'firewall_bak'
        bak.mkdir()
        (bak / '.done').touch()
        (bak / 'pkgs.txt').write_text('test.app\n')
        (bak / 'appops.test.app').write_text('garbage\n')
        (bak / 'state.test.app').write_text('enabled\n')
        (self.data / 'firewall.enable').write_text('x\n')
        result = self.run_command('uninstall-restore')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.data / 'firewall.enable').exists())

    def test_uninstall_restore_never_runs_frozen_commands_or_config(self):
        # 冻结的普通命令必须保持阻断，且不能因为新增恢复入口而被绕过。
        (self.data / 'firewall.conf').write_text('echo EXECUTED >> "$CALLS"\n')
        bak = self.data / 'firewall_bak'
        bak.mkdir()
        (bak / '.done').touch()
        (bak / 'pkgs.txt').write_text('test.app\n')
        (bak / 'appops.test.app').write_text('READ_PHONE_STATE: allow\n')
        (bak / 'state.test.app').write_text('enabled\n')
        for command in ('enable', 'disable', 'apply', 'clear', 'guard'):
            with self.subTest(command=command):
                self.assertNotEqual(self.run_command(command).returncode, 0)
        before = (self.data / 'firewall.enable').exists()
        result = self.run_command('uninstall-restore')
        self.assertEqual(result.returncode, 0)
        calls = self.log.read_text() if self.log.exists() else ''
        self.assertNotIn('EXECUTED', calls)
        self.assertNotIn('iptables', calls)
        self.assertNotIn('nft', calls)
        self.assertEqual((self.data / 'firewall.enable').exists(), before)
