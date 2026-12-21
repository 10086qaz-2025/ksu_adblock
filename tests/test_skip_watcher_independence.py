"""Watcher routing with temporary Android shadows and inert command mocks."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PKG = 'com.example.app'


class SkipWatcherIndependence(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.scripts = self.root / 'module' / 'scripts'
        self.scripts.mkdir(parents=True)
        self.data = self.root / 'state'
        self.data.mkdir()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        for name in ('guard.sh', 'fgwatch.sh', 'powerlib.sh', 'daemon_lock.sh'):
            shutil.copy(ROOT / 'scripts' / name, self.scripts / name)
        (self.scripts / 'spawn.sh').write_text('printf "%s\\n" "$*" >> "$CALLS"\n')
        (self.scripts / 'skip.sh').write_text('printf "skip %s\\n" "$*" >> "$CALLS"\n')
        (self.scripts / 'adblock.sh').write_text('printf "adblock %s\\n" "$*" >> "$CALLS"\n')
        (self.data / 'skip_apps.txt').write_text(PKG + '\n')
        self.calls = self.root / 'calls'
        self.env = dict(os.environ, ADB_DATA=str(self.data), CALLS=str(self.calls),
                        PATH=str(self.bin) + os.pathsep + os.defpath)

    def contents(self):
        return self.calls.read_text() if self.calls.exists() else ''

    def test_guard_requests_watcher_even_when_hosts_inactive(self):
        for state in ('disabled', 'suspended'):
            with self.subTest(state=state):
                self.calls.unlink(missing_ok=True)
                (self.data / state).touch()
                if state == 'suspended':
                    (self.data / 'paused').touch()
                # Prevent the existing timed unsuspend path, unrelated to skip.
                (self.data / 'suspend.until').write_text('2147483647\n')
                result = subprocess.run(['sh', str(self.scripts / 'guard.sh'), 'ensure'],
                                        env=self.env, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('fgwatch.sh', self.contents())
                self.assertNotIn('adblock ', self.contents())
                (self.data / state).unlink()
                (self.data / 'paused').unlink(missing_ok=True)

    def test_event_routes_skip_without_hosts_side_effects(self):
        # One finite event stream; replace only the outer daemon loop in the
        # shadow copy, leaving the production event handling unchanged.
        path = self.scripts / 'fgwatch.sh'
        source = path.read_text().replace('while true; do\n  t0=', 'for once in 1; do\n  t0=')
        source = source.replace('sleep 60 9<&-; else sleep 2 9<&-; fi', ':; else :; fi')
        path.write_text(source + '\nwait\n')
        logcat = self.bin / 'logcat'
        logcat.write_text('#!/bin/sh\nprintf "event [0,com.example.app/.Main,reason]\\n"\n')
        logcat.chmod(0o755)
        for state in ('disabled', 'suspended'):
            with self.subTest(state=state):
                self.calls.unlink(missing_ok=True)
                (self.data / state).touch()
                (self.data / ('skip_ts.' + PKG)).unlink(missing_ok=True)
                result = subprocess.run(['sh', str(path)], env=self.env,
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('skip routine ' + PKG, self.contents())
                self.assertNotIn('adblock ', self.contents())
                (self.data / state).unlink()


if __name__ == '__main__':
    unittest.main()
