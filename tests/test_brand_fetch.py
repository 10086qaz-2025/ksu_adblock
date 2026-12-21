"""Run fetch against a temporary module/data tree, never the installed module."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class BrandFetchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        base = Path(self.temp.name)
        module = base / 'module'
        (module / 'scripts').mkdir(parents=True)
        shutil.copy2(ROOT / 'scripts/adblock.sh', module / 'scripts/adblock.sh')
        shutil.copytree(ROOT / 'rules', module / 'rules')
        self.script = module / 'scripts/adblock.sh'
        self.data = base / 'data'
        self.hosts = base / 'hosts'
        tools = base / 'bin'
        tools.mkdir()
        # Even on Android, the isolated test must not flush DNS or mount anything.
        for name in ('ndc', 'cmd', 'mount', 'umount', 'chcon'):
            stub = tools / name
            stub.write_text('#!/bin/sh\n[ "${0##*/}" != mount ] || echo called >> "$TEST_MOUNT_LOG"\nexit 99\n')
            stub.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data),
                        ADB_HOSTS=str(self.hosts), TEST_MOUNT_LOG=str(base / 'mount.log'),
                        PATH=str(tools) + ':' + os.environ['PATH'])
        self.env.pop('ADB_NO_MOUNT', None)
        result = self.run_script('source_set', 'xiaomi', '1')
        self.assertEqual(result.returncode, 0, result.stdout)
        (self.data / 'lists/xiaomi.txt').write_text('example.org\n')

    def run_script(self, *args):
        return subprocess.run(['sh', str(self.script), *args], env=self.env,
                              text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=30)

    def test_write_failure_is_reported(self):
        (self.data / 'hosts.full').mkdir()
        self.env['ADB_NO_MOUNT'] = '1'
        result = self.run_script('fetch', 'xiaomi')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('rebuild-failed', result.stdout)
        self.assertNotIn('DONE', result.stdout)

    def test_suspended_is_deferred(self):
        (self.data / 'suspended').touch()
        result = self.run_script('fetch', 'xiaomi')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('apply-deferred', result.stdout)
        self.assertTrue((self.data / 'hosts.full').is_file())
        self.assertFalse(self.hosts.exists())
        self.assertFalse(Path(self.env['TEST_MOUNT_LOG']).exists())


if __name__ == '__main__':
    unittest.main()
