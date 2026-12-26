import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class BootLockRace(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        (self.mod / 'rules').mkdir()
        self.data = self.root / 'state'
        self.data.mkdir()
        self.env = dict(os.environ, ADB_DATA=str(self.data), TEST_ROOT=str(self.root))
        for name in ('pathlock', 'splash'):
            text = (ROOT / 'scripts' / (name + '.sh')).read_text()
            # No real /data paths or Android busybox are accessed by the copy.
            text = text.replace('/data/', str(self.root / 'shadow') + '/')
            if name == 'pathlock':
                needle = '    if [ -e "$PENDING" ]; then\n'
            else:
                needle = '    ;;\n' + 'esac\n\ncase "$1" in\n  status)'
            barrier = ('    if [ "${TEST_BARRIER:-}" = 1 ]; then\n'
                       '      : > "$TEST_ROOT/ready"\n'
                       '      while [ ! -e "$TEST_ROOT/release" ]; do sleep 0.01; done\n'
                       '    fi\n')
            self.assertIn(needle, text)
            text = text.replace(needle, barrier + needle, 1)
            (self.mod / 'scripts' / (name + '.sh')).write_text(text)
        (self.mod / 'rules/pathlock.txt').write_text('')
        (self.mod / 'rules/pathlock.apps').write_text('')
        (self.mod / 'rules/splash.rules').write_text('')

    def tearDown(self):
        self.tmp.cleanup()

    def run_cmd(self, name, *args):
        return subprocess.run(['sh', str(self.mod / 'scripts' / (name + '.sh')), *args],
                              env=self.env, capture_output=True, text=True, timeout=10)

    def prepare(self, name):
        if name == 'pathlock':
            if os.geteuid() != 0:
                self.skipTest('pathlock validates root-owned configuration')
            # Match the old fixture: there are no extra exclusions. Exercise
            # the normal explicit setup rather than bypassing the new lock gate.
            setup = self.run_cmd('pathlock', 'exclude-setup', '')
            self.assertEqual(setup.returncode, 0, setup.stdout + setup.stderr)

    def test_disable_before_delayed_boot_and_manual_apply(self):
        for name in ('pathlock', 'splash'):
            with self.subTest(name=name):
                self.prepare(name)
                flag = self.data / (name + '.enable')
                flag.touch()
                self.assertEqual(self.run_cmd(name, 'disable').returncode, 0)
                self.assertEqual(self.run_cmd(name, 'bootapply').returncode, 0)
                self.assertFalse(flag.exists())
                if name == 'splash':
                    self.assertFalse((self.data / 'splash_applied').exists())
                self.assertEqual(self.run_cmd(name, 'apply').returncode, 0)
                if name == 'splash':
                    self.assertTrue((self.data / 'splash_applied').exists())

    def test_boot_holds_mutex_and_uninstall_unlock_fails_closed(self):
        for name, restore in (('pathlock', 'unlock'), ('splash', 'unlockall')):
            with self.subTest(name=name):
                self.prepare(name)
                ready, release = self.root / 'ready', self.root / 'release'
                ready.unlink(missing_ok=True)
                release.unlink(missing_ok=True)
                flag = self.data / (name + '.enable')
                flag.touch()
                env = dict(self.env, TEST_BARRIER='1')
                proc = subprocess.Popen(['sh', str(self.mod / 'scripts' / (name + '.sh')), 'bootapply'],
                                        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                try:
                    deadline = time.monotonic() + 5
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    self.assertTrue(ready.exists())
                    # Uninstall removes the marker before invoking unlock.
                    flag.unlink()
                    self.assertNotEqual(self.run_cmd(name, restore).returncode, 0)
                finally:
                    release.touch()
                    proc.communicate(timeout=10)
                self.assertEqual(proc.returncode, 0)
                self.assertEqual(self.run_cmd(name, restore).returncode, 0)

    def test_boot_entry_points_are_used(self):
        service = (ROOT / 'service.sh').read_text()
        self.assertIn('scripts/pathlock.sh bootapply', service)
        self.assertIn('scripts/splash.sh bootapply', service)


if __name__ == '__main__':
    unittest.main()
