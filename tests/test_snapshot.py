import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts/snapshot.sh'


@unittest.skipUnless(os.geteuid() == 0, 'snapshot requires root-owned data')
class SnapshotTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.data = pathlib.Path(self.tmp.name)
        (self.data / 'hosts.full').write_text('# ksu_adblock\n127.0.0.1 localhost\n::1 localhost ip6-localhost\n0.0.0.0 example.test\n')
        (self.data / 'sources.conf').write_text(
            'builtin|1|Builtin|-\ncustom_secret|1|private|https://secret.example/\n'
            'antiad|0|Name|https://example.test/\n')

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, command):
        return subprocess.run(['sh', str(SCRIPT), command], env={**os.environ, 'ADB_DATA': str(self.data)}, capture_output=True, text=True)

    def test_snapshot_is_bounded_display_only(self):
        self.assertEqual(self.run_script('refresh').returncode, 0)
        r = self.run_script('read')
        self.assertEqual(r.returncode, 0)
        self.assertIn('freshness=fresh', r.stdout)
        self.assertNotIn('rules=', r.stdout)
        self.assertIn('source_builtin=1', r.stdout)
        self.assertNotIn('secret', r.stdout)
        self.assertNotIn('example', r.stdout)
        self.assertNotIn('custom_', r.stdout)

    def test_real_default_sources_are_accepted(self):
        default = SCRIPT.parent.parent / 'rules' / 'sources.default'
        (self.data / 'sources.conf').write_text(default.read_text())
        self.assertEqual(self.run_script('refresh').returncode, 0)
        out = self.run_script('read').stdout
        self.assertIn('source_builtin=1', out)
        self.assertNotIn('https:', out)

    def test_unknown_destination_is_not_overwritten(self):
        d = self.data / '.display-snapshot-v1'
        d.mkdir(mode=0o700)
        f = d / 'snapshot'
        f.write_text('unknown file')
        f.chmod(0o600)
        self.assertNotEqual(self.run_script('refresh').returncode, 0)
        self.assertEqual(f.read_text(), 'unknown file')

    def test_unmarked_directory_with_valid_looking_file_is_not_adopted(self):
        d = self.data / '.display-snapshot-v1'
        d.mkdir(mode=0o700)
        f = d / 'snapshot'
        content = 'snapshot=v1\ntime=1\nboot=123\nsource_builtin=1\n'
        f.write_text(content)
        f.chmod(0o600)
        self.assertNotEqual(self.run_script('read').returncode, 0)
        self.assertNotEqual(self.run_script('refresh').returncode, 0)
        self.assertEqual(f.read_text(), content)

    def test_link_input_and_link_directory_are_refused(self):
        f = self.data / 'sources.conf'
        f.unlink()
        f.symlink_to('/etc/hosts')
        self.assertNotEqual(self.run_script('refresh').returncode, 0)

    def test_stale_and_interrupted_lock(self):
        self.assertEqual(self.run_script('refresh').returncode, 0)
        f = self.data / '.display-snapshot-v1/snapshot'
        s = f.read_text()
        import re
        f.write_text(re.sub(r'time=\d+', 'time=1', s))
        self.assertIn('freshness=stale', self.run_script('read').stdout)
        (f.parent / 'lock').mkdir(mode=0o700)
        self.assertNotEqual(self.run_script('refresh').returncode, 0)
        self.assertIn('freshness=stale', self.run_script('read').stdout)

    def test_existing_0755_data_and_writable_data(self):
        self.data.chmod(0o755)
        self.assertEqual(self.run_script('refresh').returncode, 0)
        self.assertEqual(self.run_script('read').returncode, 0)
        self.data.chmod(0o775)
        self.assertNotEqual(self.run_script('read').returncode, 0)

    def test_oversized_sparse_input_is_rejected(self):
        with (self.data / 'sources.conf').open('wb') as f:
            f.truncate(262145)
        self.assertNotEqual(self.run_script('refresh').returncode, 0)

    def test_invalid_or_duplicate_sources(self):
        sources = self.data / 'sources.conf'
        original = sources.read_text()
        for bad in ('builtin|0|duplicate|-\n', 'antiad|bad|x|url\n', 'broken|1\n'):
            sources.write_text(original + bad)
            self.assertNotEqual(self.run_script('refresh').returncode, 0)

    def test_hosts_file_is_not_read(self):
        f = self.data / 'hosts.full'
        f.unlink()
        f.symlink_to('/etc/hosts')
        self.assertEqual(self.run_script('refresh').returncode, 0)

    def test_exact_ttl_clock_rollback_and_boot_change(self):
        import re
        self.assertEqual(self.run_script('refresh').returncode, 0)
        f = self.data / '.display-snapshot-v1/snapshot'
        content = f.read_text()
        fakebin = self.data / 'bin'
        fakebin.mkdir()
        date = fakebin / 'date'
        date.write_text('#!/bin/sh\necho 2000000000\n')
        date.chmod(0o755)
        def read():
            return subprocess.run(['sh', str(SCRIPT), 'read'], env={**os.environ, 'ADB_DATA': str(self.data), 'PATH': str(fakebin) + ':' + os.environ['PATH']}, capture_output=True, text=True).stdout
        for saved, expected in ((1999999700, 'fresh'), (1999999699, 'stale'), (2000000001, 'stale')):
            f.write_text(re.sub(r'time=\d+', 'time=' + str(saved), content))
            self.assertIn('freshness=' + expected, read())
        f.write_text(re.sub(r'boot=[^\n]+', 'boot=00000000', re.sub(r'time=\d+', 'time=2000000000', content)))
        self.assertIn('freshness=stale', read())


if __name__ == '__main__':
    unittest.main()
