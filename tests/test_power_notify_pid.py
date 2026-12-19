import os
import resource
import shutil
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class PowerNotifyPidTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.scripts = self.root / 'scripts'
        self.scripts.mkdir()
        self.data = self.root / 'data'
        self.data.mkdir()
        for name in ('power.sh', 'powerlib.sh'):
            shutil.copyfile(ROOT / 'scripts' / name, self.scripts / name)
        self.env = dict(os.environ, ADB_DATA=str(self.data))
        self.children = []
        for name in ('guard', 'stats', 'learn'):
            (self.scripts / (name + '.sh')).write_text(
                '#!/bin/sh\n'
                '[ "$1" = ensure ] && { echo ensure >> "$ADB_DATA/ensures"; exit 0; }\n'
                'trap \'echo hit >> "$ADB_DATA/hits"\' USR1\n'
                'echo ready >> "$ADB_DATA/ready"\n'
                'while :; do sleep 0.1 & wait $!; done\n'
            )

    def tearDown(self):
        for child in self.children:
            child.terminate()
            child.wait(timeout=5)
        self.tmp.cleanup()

    def start_child(self, name):
        child = subprocess.Popen(['sh', str(self.scripts / (name + '.sh')), 'daemon'],
                                 env=self.env, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL)
        self.children.append(child)
        ready = self.data / 'ready'
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if ready.exists() and len(ready.read_text().splitlines()) >= len(self.children):
                return child
            time.sleep(.02)
        self.fail('child failed to start')

    def apply(self):
        subprocess.run(['sh', str(self.scripts / 'power.sh'), 'apply'], env=self.env,
                       check=True, capture_output=True, timeout=10)
        time.sleep(.2)

    def hits(self):
        hits = self.data / 'hits'
        return len(hits.read_text().splitlines()) if hits.exists() else 0

    def test_each_matching_script_is_notified(self):
        for name in ('guard', 'stats', 'learn'):
            child = self.start_child(name)
            (self.data / (name + '.pid')).write_text(str(child.pid) + '\n')
        self.apply()
        self.assertEqual(self.hits(), 3)

    def test_wrong_script_and_malformed_pid_are_ignored_and_retained(self):
        child = self.start_child('guard')
        wrong = self.data / 'stats.pid'
        wrong.write_text(str(child.pid) + '\n')
        malformed = self.data / 'learn.pid'
        malformed.write_text('0' + str(child.pid) + '\n')
        self.apply()
        self.assertEqual(self.hits(), 0)
        self.assertIsNone(child.poll())
        self.assertEqual(wrong.read_text(), str(child.pid) + '\n')
        self.assertEqual(malformed.read_text(), '0' + str(child.pid) + '\n')

    def test_matching_old_process_without_usr1_handler_is_not_signalled(self):
        (self.scripts / 'guard.sh').write_text('#!/bin/sh\necho ready >> "$ADB_DATA/ready"\nwhile :; do sleep 0.1 & wait $!; done\n')
        child = self.start_child('guard')
        (self.data / 'guard.pid').write_text(str(child.pid) + '\n')
        self.apply()
        self.assertIsNone(child.poll())
        self.assertEqual(self.hits(), 0)
        self.assertFalse((self.data / 'ensures').exists())

    def shadow_failure(self, command):
        shadow = self.root / 'bin'
        shadow.mkdir(exist_ok=True)
        stub = shadow / command
        stub.write_text('#!/bin/sh\nexit 1\n')
        stub.chmod(0o755)
        self.env['PATH'] = str(shadow) + os.pathsep + os.environ['PATH']

    def power(self, *args):
        return subprocess.run(['sh', str(self.scripts / 'power.sh'), *args],
                              env=self.env, capture_output=True, text=True, timeout=10)

    def test_save_failures_preserve_old_configuration_and_do_not_notify(self):
        conf = self.data / 'power.conf'
        conf.write_text('mode=balanced\n')
        for command in ('mktemp', 'mv'):
            with self.subTest(command=command):
                self.shadow_failure(command)
                result = self.power('set_mode', 'saver')
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn('ok', result.stdout)
                self.assertEqual(conf.read_text(), 'mode=balanced\n')
                self.assertFalse((self.data / 'ensures').exists())
                (self.root / 'bin' / command).unlink()

    def test_reset_failure_does_not_notify(self):
        conf = self.data / 'power.conf'
        conf.write_text('mode=balanced\n')
        self.shadow_failure('rm')
        result = self.power('reset')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('ok', result.stdout)
        self.assertEqual(conf.read_text(), 'mode=balanced\n')
        self.assertFalse((self.data / 'ensures').exists())

    def test_write_failure_preserves_old_configuration(self):
        conf = self.data / 'power.conf'
        conf.write_text('mode=balanced\n')

        def fail_writes():
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
            resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))

        result = subprocess.run(['sh', str(self.scripts / 'power.sh'), 'set_mode', 'saver'],
                                env=self.env, capture_output=True, text=True, timeout=10,
                                preexec_fn=fail_writes)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('ok', result.stdout)
        self.assertEqual(conf.read_text(), 'mode=balanced\n')
        self.assertFalse((self.data / 'ensures').exists())

    def test_successful_save_and_reset(self):
        conf = self.data / 'power.conf'
        conf.write_text('mode=balanced\n')
        result = self.power('set_custom', 'guard=75', 'upd=0')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('ok', result.stdout)
        self.assertIn('mode=custom\n', conf.read_text())
        self.assertIn('c_guard=75\n', conf.read_text())
        self.assertIn('c_upd=0\n', conf.read_text())
        self.assertFalse((self.data / 'ensures').exists())
        result = self.power('reset')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(conf.exists())


if __name__ == '__main__':
    unittest.main()
