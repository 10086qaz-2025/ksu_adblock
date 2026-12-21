import os
import pathlib
import subprocess
import tempfile
import time
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts/appsnapshot.sh'

@unittest.skipUnless(os.geteuid() == 0, 'private directory requires root ownership')
class AppSnapshotTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = pathlib.Path(self.tmp.name)
        self.data = self.base / 'data'
        self.data.mkdir(mode=0o700)
        self.bin = self.base / 'bin'
        self.bin.mkdir()
        self.pm = self.bin / 'pm'
        self.pm.write_text('''#!/bin/sh
case "$*" in
  'list packages -s') printf 'package:android\\npackage:com.example.system\\n';;
  'list packages -3') printf 'package:com.example.app\\n';;
  *) exit 1;;
esac
''')
        self.pm.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), PATH=str(self.bin)+':'+os.environ['PATH'])
        self.snapshot = self.data / '.display-apps-v1/snapshot'

    def tearDown(self):
        self.tmp.cleanup()

    def run_helper(self, action):
        return subprocess.run(['sh', str(SCRIPT), action], env=self.env, capture_output=True, text=True, timeout=10)

    def test_refresh_and_read_display_only(self):
        self.assertEqual(self.run_helper('refresh').returncode, 0)
        result = self.run_helper('read')
        self.assertEqual(result.returncode, 0)
        self.assertIn('freshness=fresh\n', result.stdout)
        self.assertIn('system\tandroid\n', result.stdout)
        self.assertIn('user\tcom.example.app\n', result.stdout)
        self.assertTrue(result.stdout.endswith('end\t3\n'))
        self.assertEqual(self.snapshot.stat().st_mode & 0o777, 0o600)

    def test_incomplete_or_wrong_count_snapshot_is_never_treated_as_complete(self):
        self.assertEqual(self.run_helper('refresh').returncode, 0)
        original = self.snapshot.read_text()
        for incomplete in (original.rsplit('end\t', 1)[0], original.replace('end\t3\n', 'end\t2\n')):
            self.snapshot.write_text(incomplete)
            self.assertNotEqual(self.run_helper('read').returncode, 0)
            self.assertEqual(self.snapshot.read_text(), incomplete)

    def test_malformed_and_failed_query_preserve_snapshot(self):
        self.assertEqual(self.run_helper('refresh').returncode, 0)
        before = self.snapshot.read_bytes()
        for program in ["printf 'package:bad name\\n'", "exit 1", "printf 'package:android\\n'"]:
            self.pm.write_text('#!/bin/sh\n'+program+'\n')
            self.assertNotEqual(self.run_helper('refresh').returncode, 0)
            self.assertEqual(self.snapshot.read_bytes(), before)

    def test_stale_and_other_boot_rejected(self):
        self.assertEqual(self.run_helper('refresh').returncode, 0)
        original = self.snapshot.read_text()
        lines = original.splitlines()
        lines[1] = 'time\t' + str(int(time.time()) - 301)
        self.snapshot.write_text('\n'.join(lines)+'\n')
        self.assertNotEqual(self.run_helper('read').returncode, 0)
        lines = original.splitlines()
        lines[2] = 'boot\tdeadbeef'
        self.snapshot.write_text('\n'.join(lines)+'\n')
        self.assertNotEqual(self.run_helper('read').returncode, 0)

    def test_unknown_objects_are_never_overwritten(self):
        d = self.data / '.display-apps-v1'
        d.mkdir(mode=0o700)
        target = self.base / 'target'
        target.write_text('untouched')
        (d / 'owner').symlink_to(target)
        self.assertNotEqual(self.run_helper('refresh').returncode, 0)
        self.assertEqual(target.read_text(), 'untouched')

    def test_existing_lock_is_not_removed(self):
        self.assertEqual(self.run_helper('refresh').returncode, 0)
        lock = self.snapshot.parent / 'lock'
        lock.mkdir()
        (lock / 'unknown').write_text('untouched')
        self.assertNotEqual(self.run_helper('refresh').returncode, 0)
        self.assertEqual((lock / 'unknown').read_text(), 'untouched')

if __name__ == '__main__':
    unittest.main()
