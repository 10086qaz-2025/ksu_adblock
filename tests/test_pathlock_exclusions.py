import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/pathlock.sh'


class PathlockExclusions(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        self.rules = self.mod / 'rules'
        self.rules.mkdir()
        # Rewrite all hard-coded Android paths before invoking the shadow copy.
        script = SCRIPT.read_text().replace('/data/', str(self.root / 'shadow/data') + '/')
        self.script = self.mod / 'scripts/pathlock.sh'
        self.script.write_text(script)
        self.data = self.root / 'state'
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.log = self.root / 'chattr.log'
        for name, body in {
            'chattr': 'printf "%s\\n" "$*" >> "$LOG"',
            'lsattr': 'printf "%s %s\\n" ---------------- "$2"',
            'toybox': 'exit 1',
        }.items():
            path = self.bin / name
            path.write_text('#!/bin/sh\n' + body + '\n')
            path.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), LOG=str(self.log),
                        PATH=str(self.bin) + os.pathsep + os.environ['PATH'])
        self.excluded = self.target('com.example.excluded', 'adcache')
        self.fragment = self.target('com.example.allowed', 'protected/adcache')
        self.allowed = self.target('com.example.allowed', 'ordinary/adcache')
        (self.rules / 'pathlock.exclude.txt').write_text(
            '# comment\ncom.example.excluded\r\n/protected/\n')
        (self.rules / 'pathlock.patterns').write_text('adcache\n')
        (self.rules / 'pathlock.apps').write_text(
            'com.example.excluded\ncom.example.allowed\n')
        (self.rules / 'pathlock.txt').write_text(
            '\n'.join(map(str, (self.excluded, self.fragment, self.allowed))) + '\n')

    def tearDown(self):
        self.tmp.cleanup()

    def target(self, pkg, rel):
        path = self.root / 'shadow/data/data' / pkg / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
        return path

    def run_cmd(self, *args):
        return subprocess.run(['sh', str(self.script), *args], env=self.env,
                              text=True, capture_output=True, timeout=10, check=True)

    def assert_exclusions(self):
        calls = self.log.read_text() if self.log.exists() else ''
        self.assertNotIn(str(self.excluded), calls)
        self.assertNotIn(str(self.fragment), calls)
        self.assertIn(str(self.allowed), calls)
        done = (self.data / 'pathlock_done.txt').read_text()
        self.assertNotIn(str(self.excluded), done)
        self.assertNotIn(str(self.fragment), done)
        self.assertIn(str(self.allowed), done)

    def test_fixed_paths_apply(self):
        self.run_cmd('apply')
        self.assert_exclusions()

    def test_manual_lockapps(self):
        self.run_cmd('lockapps', 'com.example.excluded', 'com.example.allowed')
        self.assert_exclusions()

    def test_default_lockapps_and_applyall(self):
        for action in ('lockapps', 'applyall'):
            with self.subTest(action=action):
                self.run_cmd(action)
                self.assert_exclusions()

    def test_bootapply_obeys_exclusion(self):
        self.data.mkdir()
        (self.data / 'pathlock.enable').touch()
        self.run_cmd('bootapply')
        self.assert_exclusions()


if __name__ == '__main__':
    unittest.main()
