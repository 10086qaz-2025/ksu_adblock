import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'skiprules.sh'


class Transactions(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        (self.root / 'scripts').mkdir()
        shutil.copy(SCRIPT, self.root / 'scripts' / 'skiprules.sh')
        self.data = self.root / 'data'
        self.env = dict(os.environ, ADB_DATA=str(self.data))

    def tearDown(self):
        self.tmp.cleanup()

    def run_cmd(self, *args, input=None, env=None):
        return subprocess.run(['sh', str(self.root / 'scripts' / 'skiprules.sh'), *args],
                              input=input, text=True, capture_output=True, env=env or self.env)

    def snapshot(self):
        return {str(p.relative_to(self.data)): p.read_bytes()
                for p in self.data.rglob('*') if p.is_file()}

    def test_concurrent_add(self):
        def add(i):
            return self.run_cmd('add', 'jtj', str(i), input=f'pkg{i}|word{i}\n')
        with ThreadPoolExecutor(max_workers=12) as pool:
            results = list(pool.map(add, range(12)))
        self.assertTrue(all(r.returncode == 0 for r in results), [r.stdout for r in results])
        self.assertEqual(len(list((self.data / 'ruleset').glob('*.meta'))), 12)
        self.assertEqual(len((self.data / 'skip_rules.txt').read_text().splitlines()), 12)
        self.assertEqual((self.data / 'ruleset' / 'seq').read_text().strip(), '12')

    def test_sync_failure_rolls_back(self):
        self.assertEqual(self.run_cmd('add', 'jtj', 'one', input='pkg|one\n').returncode, 0)
        before = self.snapshot()
        (self.root / 'scripts' / 'skipapk.sh').write_text('#!/bin/sh\nexit 1\n')
        for args in [('toggle', 'r1', '0'), ('del', 'r1'), ('src', 'gkd'), ('apply',), ('add', 'gkd', 'two')]:
            result = self.run_cmd(*args, input='pkg|two\n')
            self.assertNotEqual(result.returncode, 0, args)
            self.assertEqual(self.snapshot(), before, args)

    def test_failed_mv_rolls_back(self):
        self.assertEqual(self.run_cmd('add', 'jtj', 'one', input='pkg|one\n').returncode, 0)
        before = self.snapshot()
        bindir = self.root / 'bin'
        bindir.mkdir()
        mv = bindir / 'mv'
        mv.write_text('#!/bin/sh\nexit 1\n')
        mv.chmod(0o755)
        env = dict(self.env, PATH=str(bindir) + os.pathsep + self.env['PATH'])
        result = self.run_cmd('rename', 'r1', 'new', env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.snapshot(), before)

    def test_added_identifier_is_new_rule_even_after_lexical_reordering(self):
        for i in range(1, 11):
            result = self.run_cmd('add', 'jtj', str(i), input=f'pkg{i}|word{i}\n')
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn(f'added:r{i}:1', result.stdout)

    def test_deleting_last_rule_synchronizes_empty_file(self):
        shutil.copy(SCRIPT.parent / 'skipapk.sh', self.root / 'scripts/skipapk.sh')
        env = dict(self.env, ADB_EXT=str(self.root / 'apk-files'))
        self.assertEqual(self.run_cmd('add', 'jtj', 'one', input='pkg|one\n', env=env).returncode, 0)
        result = self.run_cmd('del', 'r1', env=env)
        self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))
        self.assertEqual((self.data / 'skip_rules.txt').read_text(), '')
        self.assertEqual((self.root / 'apk-files/skip_rules.txt').read_text(), '')


if __name__ == '__main__':
    unittest.main()
