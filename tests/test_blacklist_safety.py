import os
import pathlib
import subprocess
import tempfile
import unittest
import base64

ROOT = pathlib.Path(__file__).resolve().parents[1]


class BlacklistSafety(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.data = pathlib.Path(self.temp.name) / 'data/adb/ksu_adblock'
        self.data.mkdir(parents=True)
        self.bl = self.data / 'blacklist.txt'
        self.bin = pathlib.Path(self.temp.name) / 'bin'
        self.bin.mkdir()
        self.env = dict(os.environ, ADB_DATA=str(self.data), PATH=str(self.bin) + os.pathsep + os.environ['PATH'])
        source = (ROOT / 'scripts/blacklist.sh').read_text()
        for path in ('/data', '/system', '/sdcard', '/storage'):
            source = source.replace(path, self.temp.name + path)
        self.script = pathlib.Path(self.temp.name) / 'blacklist.sh'
        self.script.write_text(source)

    def run_script(self, *args):
        return subprocess.run(['sh', str(self.script), *args], capture_output=True, timeout=10, env=self.env)

    @staticmethod
    def b64(s):
        return base64.b64encode(s).decode()

    def test_conflict_and_atomic_save(self):
        self.bl.write_bytes(b'# comment\nold.example')
        p = self.run_script('save', self.b64(b'outdated'), self.b64(b'new'))
        self.assertEqual(p.returncode, 2)
        self.assertEqual(self.bl.read_bytes(), b'# comment\nold.example')
        p = self.run_script('save', self.b64(self.bl.read_bytes()), self.b64(b'# keep\nnew.example'))
        self.assertEqual(p.returncode, 0)
        self.assertEqual(self.bl.read_bytes(), b'# keep\nnew.example')

    def test_append_preserves_and_deduplicates(self):
        self.bl.write_bytes(b'# comment\nold.example')
        self.assertEqual(self.run_script('append', 'new.example').returncode, 0)
        self.assertEqual(self.bl.read_bytes(), b'# comment\nold.example\nnew.example\n')
        self.assertEqual(self.run_script('append', 'new.example').returncode, 0)
        self.assertEqual(self.bl.read_bytes().count(b'new.example'), 1)

    def test_invalid_payload_never_replaces(self):
        self.bl.write_bytes(b'old')
        self.assertNotEqual(self.run_script('save', self.b64(b'old'), '%%%').returncode, 0)
        self.assertEqual(self.bl.read_bytes(), b'old')

    def test_read_complete(self):
        self.bl.write_bytes(b'# no final newline')
        p = self.run_script('read')
        self.assertEqual(p.returncode, 0)
        self.assertEqual(p.stdout, b'BYTES:18\n' + base64.b64encode(self.bl.read_bytes()) + b'\nBLACKLIST-END\n')

    def test_base64_failure_returns_error_and_never_replaces(self):
        self.bl.write_bytes(b'old')
        mock = self.bin / 'base64'
        mock.write_text('#!/bin/sh\nprintf partial\nexit 7\n')
        mock.chmod(0o755)
        read = self.run_script('read')
        self.assertNotEqual(read.returncode, 0)
        self.assertNotIn(b'BLACKLIST-END', read.stdout)
        save = self.run_script('save', self.b64(b'old'), self.b64(b'new'))
        self.assertNotEqual(save.returncode, 0)
        self.assertEqual(self.bl.read_bytes(), b'old')

    def test_new_value_decode_failure_never_replaces(self):
        self.bl.write_bytes(b'old')
        mock = self.bin / 'base64'
        mock.write_text('#!/bin/sh\n[ -e "$ADB_DATA/base64-called" ] && { printf partial; exit 7; }\n: > "$ADB_DATA/base64-called"\nexec /usr/bin/base64 "$@"\n')
        mock.chmod(0o755)
        p = self.run_script('save', self.b64(b'old'), self.b64(b'new'))
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(self.bl.read_bytes(), b'old')

    def test_append_then_stale_save_conflicts(self):
        self.bl.write_bytes(b'# comment\nold.example')
        baseline = self.b64(self.bl.read_bytes())
        self.assertEqual(self.run_script('append', 'concurrent.example').returncode, 0)
        updated = self.bl.read_bytes()
        result = self.run_script('save', baseline, self.b64(b'editor.example\n'))
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.bl.read_bytes(), updated)

    def test_unknown_lock_is_not_reclaimed(self):
        self.bl.write_bytes(b'old')
        lock = self.data / 'build.lock'
        lock.mkdir()
        (lock / 'pid').write_text('12345\n')
        sleep = self.bin / 'sleep'
        sleep.write_text('#!/bin/sh\nexit 0\n')
        sleep.chmod(0o755)
        result = self.run_script('append', 'new.example')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'build-lock-timeout', result.stdout)
        self.assertEqual((lock / 'pid').read_text(), '12345\n')
        self.assertEqual(self.bl.read_bytes(), b'old')


if __name__ == '__main__':
    unittest.main()
