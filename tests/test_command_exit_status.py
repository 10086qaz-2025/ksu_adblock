"""Check command status using private scripts and no Android device paths."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'


class CommandExitStatusTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.data = self.root / 'data' / 'adb' / 'ksu_adblock'
        self.data.mkdir(parents=True)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        text = SCRIPT.read_text()
        for path in ('/system_ext', '/system', '/sdcard', '/data'):
            text = text.replace(path, str(self.root) + path)
        # Only the private copy substitutes the actual mount operation.
        marker = '\ncase "$1" in\n  rollback)'
        self.assertEqual(text.count(marker), 1)
        text = text.replace(marker, '\nmount_now() { return "$TEST_MOUNT_RC"; }\n' + marker)
        self.script = self.root / 'module/scripts/adblock.sh'
        self.script.parent.mkdir(parents=True)
        self.script.write_text(text)
        self.stub('sh', '''#!/bin/sh
if [ "$2" = update ] && [ -n "$TEST_UPDATE_RC" ]; then
  echo "fake update result $TEST_UPDATE_RC"
  exit "$TEST_UPDATE_RC"
fi
exec /bin/sh "$@"
''')
        self.stub('pm', '#!/bin/sh\nexit 1\n')
        self.env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ['PATH'],
                        ADB_DATA=str(self.data), ADB_HOSTS=str(self.root / 'hosts'),
                        TEST_MOUNT_RC='0')

    def stub(self, name, content):
        path = self.bin / name
        path.write_text(content)
        path.chmod(0o755)

    def run_command(self, command, **env):
        return subprocess.run(['/bin/sh', str(self.script), command],
                              env={**self.env, **env}, capture_output=True,
                              text=True, timeout=15)

    def test_mount_status(self):
        for code in (0, 7):
            with self.subTest(code=code):
                result = self.run_command('mount', TEST_MOUNT_RC=str(code))
                self.assertEqual(result.returncode == 0, code == 0)
                self.assertIn('ok' if code == 0 else 'fail', result.stdout)

    def test_refresh_update_status(self):
        for code in (0, 7):
            with self.subTest(code=code):
                result = self.run_command('refresh', TEST_UPDATE_RC=str(code))
                self.assertEqual(result.returncode == 0, code == 0)
                self.assertEqual('done ' in result.stdout, code == 0)
                self.assertIn(f'fake update result {code}',
                              (self.data / ('auto-update.log' if code == 0 else 'auto-update.failure.log')).read_text())

    def test_refresh_held_update_lock(self):
        lock = self.data / 'update.lock'
        lock.mkdir()
        (lock / 'pid').write_text(str(os.getpid()))
        result = self.run_command('refresh', TEST_UPDATE_RC='')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('done ', result.stdout)
        self.assertIn('UPDATE_BUSY', (self.data / 'auto-update.failure.log').read_text())
        self.assertTrue(lock.is_dir())


if __name__ == '__main__':
    unittest.main()
