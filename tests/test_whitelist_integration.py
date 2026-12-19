import base64
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
NAMES = ('whitelist.txt', 'whitelist.default.disabled', 'whitelist.manual.txt', 'whitelist.init')


class WhitelistIntegration(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='wl-integration-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        (self.mod / 'rules').mkdir()
        self.script = self.mod / 'scripts/adblock.sh'
        source = (ROOT / 'scripts/adblock.sh').read_text()
        for prefix in ('/data', '/system', '/sdcard', '/storage'):
            source = source.replace(prefix, str(self.root / ('shadow-' + prefix[1:])))
        self.script.write_text(source)
        shutil.copyfile(ROOT / 'scripts/whitelist_txn.sh', self.mod / 'scripts/whitelist_txn.sh')
        (self.mod / 'rules/whitelist.default').write_text('old.example\n')
        (self.mod / 'rules/sources.default').write_text('builtin|1|Builtin|builtin:rules/example.txt\n')
        (self.mod / 'rules/example.txt').write_text('ads.example\n')
        self.data = self.root / 'state'
        self.data.mkdir()
        (self.data / 'sources.conf').write_text('builtin|1|Builtin|builtin:rules/example.txt\n')
        self.old = {'whitelist.txt': b'old.example\n', 'whitelist.default.disabled': b'disabled.example\n',
                    'whitelist.manual.txt': b'manual.example\n', 'whitelist.init': b'old marker\n'}
        for name, content in self.old.items():
            (self.data / name).write_bytes(content)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.env = dict(os.environ, ADB_DATA=str(self.data), ADB_HOSTS=str(self.root / 'hosts'),
                        ADB_NO_MOUNT='1', PATH=str(self.bin) + ':' + os.environ['PATH'])

    def run_script(self, *args):
        return subprocess.run(['sh', str(self.script), *args], env=self.env,
                              text=True, capture_output=True, timeout=30)

    def encode(self, text):
        return base64.b64encode(text.encode()).decode()

    def fake_mv(self, body):
        p = self.bin / 'mv'
        p.write_text('#!/bin/sh\n' + body + '\nexec /usr/bin/mv "$@"\n')
        p.chmod(0o755)

    def test_success_and_existing_semantics(self):
        r = self.run_script('wl_save', self.encode('# keep comment\nnew.example\n'))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('apply-deferred', r.stdout)
        self.assertEqual((self.data / 'whitelist.txt').read_text(), '# keep comment\nnew.example\n')
        self.assertIn('old.example', (self.data / 'whitelist.default.disabled').read_text())
        self.assertIn('new.example', (self.data / 'whitelist.manual.txt').read_text())
        self.assertFalse((self.data / '.whitelist.pending').exists())

    def test_invalid_input_preserves_old_files(self):
        r = self.run_script('wl_save', '%%%')
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse((self.data / '.whitelist.pending').exists())
        for name, value in self.old.items():
            self.assertEqual((self.data / name).read_bytes(), value)

    def test_mid_commit_failure_keeps_backups_and_blocks_build(self):
        self.fake_mv('case "$*" in *new.whitelist.default.disabled*) exit 1;; esac')
        r = self.run_script('wl_save', self.encode('new.example\n'))
        self.assertNotEqual(r.returncode, 0)
        pending = self.data / '.whitelist.pending'
        self.assertTrue((pending / 'prepared').exists())
        for name, value in self.old.items():
            self.assertEqual((pending / ('old.' + name)).read_bytes(), value)
        self.assertNotEqual(self.run_script('rebuild').returncode, 0)
        self.assertNotEqual(self.run_script('whitelist_init').returncode, 0)
        self.assertTrue(pending.is_dir())

    def test_whitelist_normalizer_failure_preserves_published_hosts(self):
        old_hosts = b'# previous\n0.0.0.0 old.example\n'
        (self.data / 'hosts.full').write_bytes(old_hosts)
        (self.root / 'hosts').write_bytes(old_hosts)
        fake = self.bin / 'busybox'
        fake.write_text('''#!/bin/sh
if [ "$1" = awk ]; then
  for arg in "$@"; do [ "$arg" != "$ADB_DATA/whitelist.txt" ] || exit 9; done
fi
exec /usr/bin/busybox "$@"
''')
        fake.chmod(0o755)
        r = self.run_script('rebuild')
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual((self.data / 'hosts.full').read_bytes(), old_hosts)
        self.assertEqual((self.root / 'hosts').read_bytes(), old_hosts)

    def test_kill_during_commit_keeps_recovery_evidence(self):
        self.fake_mv('''case "$*" in *new.whitelist.default.disabled*)
          : > "$TEST_BARRIER"; while [ ! -e "$TEST_RELEASE" ]; do sleep 0.05; done ;; esac''')
        self.env['TEST_BARRIER'] = str(self.root / 'barrier')
        self.env['TEST_RELEASE'] = str(self.root / 'release')
        p = subprocess.Popen(['sh', str(self.script), 'wl_save', self.encode('new.example\n')],
                             env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, start_new_session=True)
        try:
            deadline = time.monotonic() + 10
            while not (self.root / 'barrier').exists() and time.monotonic() < deadline:
                time.sleep(.02)
            self.assertTrue((self.root / 'barrier').exists())
            os.killpg(p.pid, signal.SIGKILL)
            p.communicate(timeout=10)
            pending = self.data / '.whitelist.pending'
            self.assertTrue((pending / 'prepared').exists())
            for name, value in self.old.items():
                self.assertEqual((pending / ('old.' + name)).read_bytes(), value)
            # SIGKILL can leave the known lock. This test checks and removes only
            # the lock belonging to the just-killed test process, never a real lock.
            lock = self.data / 'build.lock'
            self.assertEqual((lock / 'pid').read_text().strip(), str(p.pid))
            (lock / 'pid').unlink(); lock.rmdir()
            self.assertNotEqual(self.run_script('rebuild').returncode, 0)
            self.assertTrue(pending.is_dir())
        finally:
            if p.poll() is None:
                os.killpg(p.pid, signal.SIGKILL)
                p.communicate(timeout=10)


if __name__ == '__main__':
    unittest.main()
