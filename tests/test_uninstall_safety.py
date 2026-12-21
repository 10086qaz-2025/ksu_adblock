import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'uninstall.sh'


class UninstallSafetyTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.module = root / 'module'
        self.scripts = self.module / 'scripts'
        self.scripts.mkdir(parents=True)
        self.data = root / 'data'
        self.data.mkdir()
        self.bin = root / 'bin'
        self.bin.mkdir()
        shutil.copyfile(SOURCE, self.module / 'uninstall.sh')
        for name in ('firewall', 'pathlock', 'observe', 'skipapk'):
            self.stub(name, 'exit 0')
        # Fail closed if uninstall unexpectedly invokes a system-mutating command.
        for name in ('chattr', 'chmod', 'pm', 'iptables', 'ip6tables', 'nft', 'cmd', 'toybox'):
            p = self.bin / name
            p.write_text('#!/bin/sh\necho invoked >> "$ADB_DATA/forbidden"\nexit 1\n')
            p.chmod(0o755)

    def stub(self, name, body):
        (self.scripts / (name + '.sh')).write_text('#!/bin/sh\n' + body + '\n')

    def run_uninstall(self):
        env = os.environ.copy()
        env.update(ADB_DATA=str(self.data), PATH=str(self.bin) + ':/usr/bin:/bin')
        return subprocess.run(['sh', str(self.module / 'uninstall.sh')], env=env,
                              text=True, capture_output=True, timeout=10)

    def test_success_preserves_data_and_never_scans_rules(self):
        (self.data / 'user-data').write_text('important')
        (self.data / 'pathlock_user.txt').write_text('/data/unowned\n')
        self.stub('splash', 'echo unsafe >> "$ADB_DATA/forbidden"')
        self.stub('skipapk', 'echo invoked >> "$ADB_DATA/forbidden"; exit 1')
        result = self.run_uninstall()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.data / 'user-data').read_text(), 'important')
        self.assertFalse((self.data / 'forbidden').exists())
        self.assertIn('system', (self.data / 'uninstall.log').read_text())
        self.assertIn('组件及无障碍授权已保留', (self.data / 'uninstall.log').read_text())

    def test_failures_and_pending_preserve_records(self):
        for component in ('firewall', 'pathlock'):
            with self.subTest(component=component):
                self.stub(component, 'echo injected-error; exit 1')
                (self.data / 'firewall.enable').touch()
                (self.data / 'pathlock.pending').write_text('/data/unknown\n')
                (self.data / 'pathlock_done.txt').write_text('/data/locked\n')
                result = self.run_uninstall()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((self.data / 'pathlock.pending').read_text(), '/data/unknown\n')
                self.assertEqual((self.data / 'pathlock_done.txt').read_text(), '/data/locked\n')
                log = (self.data / 'uninstall.log').read_text()
                self.assertIn('injected-error', log)
                self.assertIn('保留', log)
                self.stub(component, 'exit 0')

    def test_splash_fake_success_with_residual_record_fails(self):
        self.stub('splash', 'echo called >> "$ADB_DATA/splash-called"; exit 0')
        record = self.data / 'splash_locked.list'
        record.write_text('com.example.app cache/item\n')
        result = self.run_uninstall()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(record.read_text(), 'com.example.app cache/item\n')
        self.assertTrue((self.data / 'splash-called').exists())
        self.assertFalse((self.data / 'forbidden').exists())
        self.assertIn('splash', (self.data / 'uninstall.log').read_text())

    def test_splash_recorded_unlock_can_finish(self):
        self.stub('splash', ': > "$ADB_DATA/splash_locked.list"; exit 0')
        record = self.data / 'splash_locked.list'
        record.write_text('com.example.app cache/item\n')
        result = self.run_uninstall()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(record.read_text(), '')

    def test_enabled_splash_is_quiesced_even_before_first_record(self):
        (self.data / 'splash.enable').touch()
        self.stub('splash', 'echo called >> "$ADB_DATA/splash-called"; exit 1')
        result = self.run_uninstall()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.data / 'splash.enable').exists())
        self.assertTrue((self.data / 'splash-called').exists())
        self.assertIn('splash 恢复失败', (self.data / 'uninstall.log').read_text())

    def test_missing_script_and_generic_pending_are_failures(self):
        (self.scripts / 'firewall.sh').unlink()
        (self.data / 'firewall.enable').touch()
        (self.data / 'rebuild.pending').write_text('pending')
        result = self.run_uninstall()
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.data / 'rebuild.pending').exists())
        self.assertIn('脚本缺失', (self.data / 'uninstall.log').read_text())

    def test_valid_rebuild_request_is_not_uninstall_transaction(self):
        pending = self.data / 'rebuild.pending'
        for content in ('missing\n', '131\n'):
            pending.write_text(content)
            result = self.run_uninstall()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(pending.read_text(), content)

    def test_unknown_firewall_marker_and_symbolic_log_are_preserved(self):
        foreign = self.data.parent / 'other'
        foreign.write_text('keep')
        (self.data / 'uninstall.log').symlink_to(foreign)
        marker = self.data / 'firewall.enable'
        marker.write_text('legacy')
        self.stub('firewall', 'exit 1')
        result = self.run_uninstall()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(foreign.read_text(), 'keep')
        self.assertEqual(marker.read_text(), 'legacy')


if __name__ == '__main__':
    unittest.main()
