"""guard 在 PID 记录丢失时只恢复真实进程，禁用时不恢复过期暂停。"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class GuardPidRecoveryTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.scripts = self.root / 'module' / 'scripts'
        self.scripts.mkdir(parents=True)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.calls = self.root / 'calls'
        for name in ('guard.sh', 'powerlib.sh', 'daemon_lock.sh'):
            shutil.copy(ROOT / 'scripts' / name, self.scripts / name)
        (self.scripts / 'spawn.sh').write_text('printf "spawn %s\\n" "$*" >> "$CALLS"\n')
        (self.scripts / 'adblock.sh').write_text(
            'printf "adblock %s\\n" "$*" >> "$CALLS"\n'
            'case "$1" in status-desc) exit 0 ;; unsuspend) exit "${UNSUSPEND_RC:-0}" ;; esac\n')
        self.env = dict(os.environ, ADB_DATA=str(self.data), CALLS=str(self.calls))
        self.children = []

    def tearDown(self):
        for child in self.children:
            child.terminate()
            child.wait(timeout=5)

    def ensure(self, **extra):
        return subprocess.run(['sh', str(self.scripts / 'guard.sh'), 'ensure'],
                              env=dict(self.env, **extra), capture_output=True, text=True, timeout=15)

    def start_watcher(self):
        path = self.scripts / 'fgwatch.sh'
        path.write_text('#!/bin/sh\nsleep 30\n')
        child = subprocess.Popen(['sh', str(path)])
        self.children.append(child)
        time.sleep(.25)
        return child

    def log(self):
        return (self.data / 'guard.log').read_text() if (self.data / 'guard.log').exists() else ''

    def test_missing_pid_file_is_recovered_without_spawn(self):
        (self.data / 'skip_apps.txt').write_text('com.example.app\n')
        watcher = self.start_watcher()
        result = self.ensure()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.data / 'fgwatch.pid').read_text().strip(), str(watcher.pid))
        calls = self.calls.read_text() if self.calls.exists() else ''
        self.assertNotIn('spawn fgwatch', calls)
        self.assertIn('skip=1', result.stdout)

    def test_stale_pid_file_is_not_trusted(self):
        (self.data / 'skip_apps.txt').write_text('com.example.app\n')
        watcher = self.start_watcher()
        # 旧记录指向无关进程：必须重新识别，不能把无关进程当成监听器
        (self.data / 'fgwatch.pid').write_text(str(os.getpid()) + '\n')
        result = self.ensure()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.data / 'fgwatch.pid').read_text().strip(), str(watcher.pid))
        calls = self.calls.read_text() if self.calls.exists() else ''
        self.assertNotIn('spawn fgwatch', calls)
        self.assertIn('skip=1', result.stdout)

    def test_expired_suspend_is_not_resumed_when_disabled(self):
        for flag in ('disabled', 'suspended', 'paused'):
            (self.data / flag).touch()
        (self.data / 'suspend.until').write_text('1\n')
        result = self.ensure()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls.read_text() if self.calls.exists() else ''
        self.assertNotIn('adblock unsuspend', calls)
        self.assertIn('拦截已关闭', self.log())

    def test_expired_suspend_still_resumed_when_enabled(self):
        (self.data / 'suspended').touch()
        (self.data / 'paused').touch()
        (self.data / 'suspend.until').write_text('1\n')
        result = self.ensure()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls.read_text() if self.calls.exists() else ''
        self.assertIn('adblock unsuspend', calls)

    def test_failed_automatic_resume_refreshes_description_once(self):
        (self.data / 'suspended').touch()
        (self.data / 'paused').touch()
        (self.data / 'suspend.until').write_text('1\n')
        result = self.ensure(UNSUSPEND_RC='1')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls.read_text() if self.calls.exists() else ''
        self.assertEqual(calls.count('adblock status-desc'), 1)
        self.assertIn('恢复未确认', self.log())


if __name__ == '__main__':
    unittest.main()
