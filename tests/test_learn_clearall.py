import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ClearAllTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        scripts = self.mod / 'scripts'
        scripts.mkdir(parents=True)
        # Never probe real Android paths, even when the tests run on a phone.
        source = (ROOT / 'scripts/learn.sh').read_text().replace('/data/', str(self.root) + '/data/')
        (scripts / 'learn.sh').write_text(source)
        shutil.copy(ROOT / 'scripts/powerlib.sh', scripts / 'powerlib.sh')
        shutil.copy(ROOT / 'scripts/daemon_lock.sh', scripts / 'daemon_lock.sh')
        (scripts / 'adblock.sh').write_text(
            '#!/bin/sh\nprintf "%s\\n" "$1" >> "$TEST_LOG"\n'
            'if [ "$MUTATE" = 1 ]; then printf "new.example\\n" > "$ADB_DATA/learned.txt"; printf "com.new.app\\n" > "$ADB_DATA/monitor_apps.txt"; fi\n'
            '[ "$FAIL_REBUILD" != 1 ]\n')
        self.data = self.root / 'state'
        self.data.mkdir()
        (self.data / 'scan').mkdir()
        (self.data / 'learned.txt').write_text('ads.example.com\n')
        (self.data / 'monitor_apps.txt').write_text('com.example.app\n')
        (self.data / 'scan/com.example.app.txt').write_text('ads.example.com|s\n')
        (self.data / 'whitelist.txt').write_text('untouched\n')
        (self.data / 'sources.txt').write_text('untouched\n')
        self.env = dict(os.environ, ADB_DATA=str(self.data), TEST_LOG=str(self.root / 'calls'),
                        APP_ROOT=str(self.root / 'apps'))
        self.daemon = None

    def tearDown(self):
        if self.daemon and self.daemon.poll() is None:
            self.daemon.terminate()
            self.daemon.wait(timeout=5)
        self.tmp.cleanup()

    def run_clear(self, **env):
        return subprocess.run(['sh', str(self.mod / 'scripts/learn.sh'), 'clearall'],
                              env=dict(self.env, **env), capture_output=True, text=True, timeout=15)

    def test_success_stops_daemon_and_rebuilds(self):
        self.daemon = subprocess.Popen(['sh', str(self.mod / 'scripts/learn.sh'), 'daemon'],
                                       env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(100):
            if (self.data / 'learn.pid').exists():
                break
            time.sleep(.02)
        self.assertTrue((self.data / 'learn.pid').exists())
        result = self.run_clear()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.daemon.wait(timeout=5)
        self.assertEqual((self.root / 'calls').read_text(), 'rebuild\n')
        self.assertEqual((self.data / 'learned.txt').read_text(), '')
        self.assertEqual((self.data / 'monitor_apps.txt').read_text(), '')
        self.assertFalse((self.data / 'scan/com.example.app.txt').exists())
        self.assertEqual((self.data / 'whitelist.txt').read_text(), 'untouched\n')
        self.assertEqual((self.data / 'sources.txt').read_text(), 'untouched\n')

    def test_failed_rebuild_preserves_recoverable_state(self):
        result = self.run_clear(FAIL_REBUILD='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('clearall-fail', result.stderr)
        self.assertEqual((self.data / 'learned.txt').read_text(), '')
        self.assertEqual((self.data / 'monitor_apps.txt').read_text(), '')
        self.assertTrue((self.data / 'scan/com.example.app.txt').exists())
        backups = list(self.data.glob('learn-clearall-backup.*'))
        self.assertEqual(len(backups), 1)
        self.assertEqual((backups[0] / 'learned.txt').read_text(), 'ads.example.com\n')
        self.assertEqual((backups[0] / 'monitor_apps.txt').read_text(), 'com.example.app\n')

    def test_failed_rebuild_does_not_overwrite_concurrent_changes(self):
        result = self.run_clear(FAIL_REBUILD='1', MUTATE='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.data / 'learned.txt').read_text(), 'new.example\n')
        self.assertEqual((self.data / 'monitor_apps.txt').read_text(), 'com.new.app\n')


if __name__ == '__main__':
    unittest.main()
