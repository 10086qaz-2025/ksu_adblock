import os
import pathlib
import subprocess
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'scripts/appstatus_snapshot.sh'


class AppStatusSnapshotTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.data = pathlib.Path(self.tmp.name) / 'data'
        self.data.mkdir(mode=0o700)
        self.ext = pathlib.Path(self.tmp.name) / 'ext'
        self.ext.mkdir(mode=0o700)
        self.env = dict(os.environ, ADB_DATA=str(self.data), ADB_EXT=str(self.ext))

    def tearDown(self):
        self.tmp.cleanup()

    def run_status(self, command):
        return subprocess.run(['sh', str(SCRIPT), command], env=self.env,
                              text=True, capture_output=True, timeout=20)

    def test_read_is_pure_and_refresh_has_explicit_unknown(self):
        self.assertNotEqual(self.run_status('read').returncode, 0)
        self.assertEqual(list(self.data.iterdir()), [])
        self.assertEqual(self.run_status('refresh').returncode, 0)
        out = self.run_status('read')
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn('freshness=fresh\nappstatus_snapshot=v1\n', out.stdout)
        for item in ('learn_auto=0', 'splash_enabled=0', 'splash_legacy=0',
                     'splash_registered=0', 'skip_state=unknown',
                     'skip_mode=legacy', 'splash_chattr=unknown', 'other=unknown'):
            self.assertIn(item + '\n', out.stdout)

    def test_legacy_and_invalid_markers(self):
        (self.data / 'auto_learn_on').symlink_to('/does/not/exist')
        (self.data / 'splash_locked.list').write_text('one\ntwo\n')
        (self.data / 'splash_skip.txt').symlink_to('/does/not/exist')
        self.assertEqual(self.run_status('refresh').returncode, 0)
        out = self.run_status('read').stdout
        for item in ('learn_auto=unknown', 'splash_enabled=1', 'splash_legacy=1',
                     'splash_registered=2', 'splash_skipped=unknown'):
            self.assertIn(item + '\n', out)

    def test_existing_untrusted_snapshot_and_lock_are_preserved(self):
        self.assertEqual(self.run_status('refresh').returncode, 0)
        directory = self.data / '.display-app-status-v1'
        snapshot = directory / 'snapshot'
        snapshot.write_text('foreign data\n')
        self.assertNotEqual(self.run_status('refresh').returncode, 0)
        self.assertEqual(snapshot.read_text(), 'foreign data\n')
        self.assertNotEqual(self.run_status('read').returncode, 0)
        (directory / 'lock').mkdir()
        (directory / 'lock' / 'foreign').write_text('keep')
        self.assertNotEqual(self.run_status('refresh').returncode, 0)
        self.assertEqual((directory / 'lock' / 'foreign').read_text(), 'keep')

    def test_stale_boot_and_truncation_fail_closed(self):
        self.assertEqual(self.run_status('refresh').returncode, 0)
        snapshot = self.data / '.display-app-status-v1/snapshot'
        original = snapshot.read_text()
        lines = original.splitlines()
        lines[1] = 'time=1'
        snapshot.write_text('\n'.join(lines) + '\n')
        self.assertNotEqual(self.run_status('read').returncode, 0)
        lines = original.splitlines()
        lines[2] = 'boot=1234'
        snapshot.write_text('\n'.join(lines) + '\n')
        self.assertNotEqual(self.run_status('read').returncode, 0)
        snapshot.write_text(original.replace('end=1\n', ''))
        self.assertNotEqual(self.run_status('read').returncode, 0)
        snapshot.write_text(original.rstrip('\n'))
        self.assertNotEqual(self.run_status('read').returncode, 0)

    def test_power_saving_snapshot_is_visible_but_marked_stale(self):
        self.assertEqual(self.run_status('refresh').returncode, 0)
        snapshot = self.data / '.display-app-status-v1/snapshot'
        lines = snapshot.read_text().splitlines()
        lines[1] = 'time=' + str(int(time.time()) - 900)
        snapshot.write_text('\n'.join(lines) + '\n')
        out = self.run_status('read')
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertTrue(out.stdout.startswith('freshness=stale\n'))
        lines[1] = 'time=' + str(int(time.time()) - 2200)
        snapshot.write_text('\n'.join(lines) + '\n')
        self.assertNotEqual(self.run_status('read').returncode, 0)

    def test_independent_off_and_inconsistent_are_not_conflated(self):
        bin_dir = pathlib.Path(self.tmp.name) / 'bin'
        bin_dir.mkdir()
        pm = bin_dir / 'pm'
        pm.write_text('#!/bin/sh\necho package:io.ksuadblock.skip\n')
        pm.chmod(0o700)
        self.env['PATH'] = str(bin_dir) + os.pathsep + self.env['PATH']
        for path in (self.data / 'skip_independent', self.data / 'skip_feature.off',
                     self.ext / 'skip_off'):
            path.touch()
        self.assertEqual(self.run_status('refresh').returncode, 0)
        out = self.run_status('read').stdout
        self.assertIn('skip_mode=independent\n', out)
        self.assertIn('skip_state=off\n', out)
        (self.ext / 'skip_off').unlink()
        self.assertEqual(self.run_status('refresh').returncode, 0)
        self.assertIn('skip_state=unknown\n', self.run_status('read').stdout)


if __name__ == '__main__':
    unittest.main()
