"""关闭拦截后：不允许再暂停，也不允许到期恢复重新挂载。"""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SuspendDisabledSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.live = self.root / 'live-hosts'
        self.live.write_text('clean\n')
        self.mounts = self.root / 'mounts'
        self.mounts.write_text('')
        self.mountinfo = self.root / 'mountinfo'
        self.mountinfo.write_text('1 0 8:1 / / rw - ext4 /dev/root rw\n')
        script = (ROOT / 'scripts/adblock.sh').read_text()
        script = script.replace('/system/etc/hosts', str(self.live))
        script = script.replace('/proc/mounts', str(self.mounts))
        script = script.replace('/proc/self/mountinfo', str(self.mountinfo))
        script = script.replace('/data/', str(self.root / 'android-data') + '/')
        (self.mod / 'scripts/adblock.sh').write_text(script)
        (self.mod / 'system/etc').mkdir(parents=True)
        (self.mod / 'system/etc/hosts').write_text('clean\n')
        (self.mod / 'module.prop').write_text('id=ksu_adblock\nversion=v0\nversionCode=1\ndescription=x\n')
        (self.data / 'hosts.full').write_text('0.0.0.0 a.example\n' * 20)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        for name, body in {
            'mount': 'echo mount >> "$TEST_CALLS"\ncp "$ADB_HOSTS" "$LIVE"',
            'umount': 'echo umount >> "$TEST_CALLS"\nrm -f "$ADB_HOSTS"',
            'sleep': 'exit 0',
        }.items():
            f = self.bin / name
            f.write_text('#!/bin/sh\n' + body + '\n')
            f.chmod(0o755)
        self.calls = self.root / 'calls'
        self.env = dict(os.environ, ADB_DATA=str(self.data), ADB_HOSTS=str(self.mod / 'system/etc/hosts'),
                        LIVE=str(self.live), INFO=str(self.mountinfo), TEST_CALLS=str(self.calls),
                        PATH=str(self.bin) + ':' + os.environ['PATH'])

    def run_ab(self, *args):
        return subprocess.run(['sh', str(self.mod / 'scripts/adblock.sh'), *args],
                              env=self.env, capture_output=True, text=True, timeout=15)

    def calls_text(self):
        return self.calls.read_text() if self.calls.exists() else ''

    def test_disabled_expired_suspend_cannot_remount(self):
        for flag in ('disabled', 'suspended', 'paused'):
            (self.data / flag).touch()
        (self.data / 'suspend.until').write_text('1\n')
        result = self.run_ab('unsuspend')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('拦截已关闭', result.stderr)
        self.assertEqual(self.calls_text(), '', '未确认挂载前不得动挂载')
        self.assertTrue((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'disabled').exists())

    def test_disabled_refuses_manual_suspend(self):
        (self.data / 'disabled').touch()
        result = self.run_ab('suspend', '15')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('拦截已关闭', result.stderr)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertFalse((self.data / 'suspend.until').exists())
        self.assertEqual(self.calls_text(), '')

    def test_suspend_status_reports_disabled(self):
        (self.data / 'disabled').touch()
        result = self.run_ab('suspend-status')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('enabled=0', result.stdout)
        self.assertIn('suspended=0', result.stdout)

    def test_enabled_path_still_reports_enabled_flag(self):
        result = self.run_ab('suspend-status')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('enabled=1', result.stdout)


if __name__ == '__main__':
    unittest.main()
