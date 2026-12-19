import os
import pathlib
import subprocess
import tempfile
import unittest

LIB = pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'whitelist_txn.sh'
NAMES = ['whitelist.txt', 'whitelist.default.disabled', 'whitelist.manual.txt', 'whitelist.init']


class TransactionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='wl txn ')
        self.root = pathlib.Path(self.tmp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.sources = []
        for i in range(3):
            p = self.root / ('input %d' % i)
            p.write_bytes(bytes([i, 0, 255, 10]))
            self.sources.append(p)
        for i, name in enumerate(NAMES):
            (self.data / name).write_bytes(('old%d' % i).encode())

    def tearDown(self):
        self.tmp.cleanup()

    def run_txn(self, extra=''):
        env = dict(os.environ, DATA=str(self.data), PATH=str(self.bin) + ':' + os.environ['PATH'])
        return subprocess.run(['sh', '-c', '. "$1"; shift; ' + extra + ' wl_txn_commit "$@"',
                               'sh', str(LIB), *map(str, self.sources)], env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def inject(self, command, body):
        path = self.bin / command
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def test_success_and_repeat(self):
        for _ in range(2):
            result = self.run_txn()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse((self.data / '.whitelist.pending').exists())
            for i, name in enumerate(NAMES[:3]):
                self.assertEqual((self.data / name).read_bytes(), self.sources[i].read_bytes())
            self.assertEqual((self.data / NAMES[3]).read_bytes(), b'')
            self.assertEqual(list(self.data.glob('.whitelist.completed.*')), [])

    def test_failed_second_move_keeps_complete_backup(self):
        (self.data / NAMES[0]).chmod(0o640)
        self.inject('mv', 'case "$*" in *new.whitelist.default.disabled*) exit 1;; esac\nexec /usr/bin/mv "$@"')
        result = self.run_txn()
        self.assertNotEqual(result.returncode, 0)
        pending = self.data / '.whitelist.pending'
        self.assertTrue((pending / 'prepared').exists())
        for i, name in enumerate(NAMES):
            self.assertEqual((pending / ('old.' + name)).read_bytes(), ('old%d' % i).encode())
            self.assertTrue((pending / ('present.' + name)).exists())
        self.assertEqual((pending / ('old.' + NAMES[0])).stat().st_mode & 0o777, 0o640)
        self.assertEqual((self.data / NAMES[0]).read_bytes(), self.sources[0].read_bytes())
        self.assertEqual((self.data / NAMES[1]).read_bytes(), b'old1')
        before = sorted(p.name for p in pending.iterdir())
        self.assertNotEqual(self.run_txn().returncode, 0)
        self.assertEqual(before, sorted(p.name for p in pending.iterdir()))

    def test_copy_failure_never_changes_targets(self):
        self.inject('cp', 'exit 1')
        self.assertNotEqual(self.run_txn().returncode, 0)
        self.assertTrue((self.data / '.whitelist.pending').is_dir())
        for i, name in enumerate(NAMES):
            self.assertEqual((self.data / name).read_bytes(), ('old%d' % i).encode())

    def test_absent_record_and_dangling_pending(self):
        (self.data / NAMES[2]).unlink()
        self.inject('mv', 'case "$*" in *new.whitelist.txt*) exit 1;; esac\nexec /usr/bin/mv "$@"')
        self.assertNotEqual(self.run_txn().returncode, 0)
        self.assertTrue((self.data / '.whitelist.pending' / ('absent.' + NAMES[2])).exists())

    def test_unsupported_mv_fails_before_pending(self):
        self.inject('mv', 'exit 1')
        result = self.run_txn()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'mv -fT', result.stderr)
        self.assertFalse((self.data / '.whitelist.pending').exists())
        self.assertEqual(list(self.data.glob('.whitelist.probe.*')), [])
        for i, name in enumerate(NAMES):
            self.assertEqual((self.data / name).read_bytes(), ('old%d' % i).encode())

    def test_committed_cleanup_failure_is_reported(self):
        self.inject('rm', 'case "$*" in */txn/prepared*) exit 1;; esac\nexec /usr/bin/rm "$@"')
        result = self.run_txn()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'committed; cleanup incomplete', result.stderr)
        self.assertIn(b'do not blindly replay', result.stderr)
        self.assertFalse((self.data / '.whitelist.pending').exists())
        self.assertEqual(len(list(self.data.glob('.whitelist.completed.*/txn/prepared'))), 1)
        for i, name in enumerate(NAMES[:3]):
            self.assertEqual((self.data / name).read_bytes(), self.sources[i].read_bytes())
        self.assertEqual((self.data / NAMES[3]).read_bytes(), b'')

    def test_existing_dangling_pending_is_untouched(self):
        p = self.data / '.whitelist.pending'
        p.symlink_to('missing')
        self.assertNotEqual(self.run_txn().returncode, 0)
        self.assertTrue(p.is_symlink())
        self.assertEqual(os.readlink(p), 'missing')

    def test_symlink_target_and_input_rejected(self):
        target = self.data / NAMES[0]
        target.unlink()
        target.symlink_to(self.sources[0])
        self.assertNotEqual(self.run_txn().returncode, 0)
        self.assertTrue(target.is_symlink())
        self.assertEqual(self.sources[0].read_bytes(), bytes([0, 0, 255, 10]))


if __name__ == '__main__':
    unittest.main()
