import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor

GUARD = Path(__file__).resolve().parents[1] / 'scripts/guard.sh'


class GuardAutoUpdate(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.boot = self.root / 'boot'
        self.boot.write_text('1234-5678\n')
        self.clock = self.root / 'clock'
        self.clock.write_text('100000\n')
        self.fake('date', 'cat "$CLOCK"\n')
        self.fake_at(self.mod / 'scripts/spawn.sh', 'echo spawn >> "$CALLS"\nexit "${SPAWN_RC:-0}"\n')
        (self.data / 'auto_update').touch()
        (self.data / 'last_auto_ts').write_text('1\n')
        text = GUARD.read_text()
        self.function = text.split('auto_update() {', 1)[1].split('\n}\n', 1)[0]
        self.function = self.function.replace('/proc/sys/kernel/random/boot_id', str(self.boot))
        self.env = dict(os.environ, ADB_DATA=str(self.data), TEST_MOD=str(self.mod),
                        CLOCK=str(self.clock), CALLS=str(self.root / 'calls'),
                        PATH=str(self.bin) + ':' + os.environ['PATH'])

    def fake_at(self, path, body):
        path.write_text('#!/bin/sh\n' + body)
        path.chmod(0o755)

    def fake(self, name, body):
        self.fake_at(self.bin / name, body)

    def run_auto(self, **kwargs):
        program = 'DATA=$ADB_DATA\nMODDIR=$TEST_MOD\nP_UPD=${TEST_PERIOD:-1}\nglog() { echo "$*"; }\nauto_update() {' + self.function + '\n}\nauto_update\n'
        return subprocess.run(['sh', '-c', program], env=dict(self.env, **kwargs),
                              text=True, capture_output=True, timeout=15)

    def calls(self):
        path = self.root / 'calls'
        return path.read_text().splitlines() if path.exists() else []

    def test_failure_is_backed_off_without_changing_success_time(self):
        result = self.run_auto(SPAWN_RC='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.data / 'last_auto_ts').read_text(), '1\n')
        self.assertEqual((self.data / 'last_auto_attempt').read_text(), '100000\n')
        self.assertEqual(self.calls(), ['spawn'])
        self.run_auto()
        self.clock.write_text('103599\n'); self.run_auto()
        self.assertEqual(self.calls(), ['spawn'])
        self.clock.write_text('103600\n'); self.run_auto()
        self.assertEqual(self.calls(), ['spawn', 'spawn'])

    def test_unknown_lock_and_active_update_are_not_removed(self):
        lock = self.data / 'auto-attempt.lock.1234-5678'
        lock.mkdir()
        self.run_auto()
        self.assertTrue(lock.is_dir())
        self.assertEqual(self.calls(), [])
        lock.rmdir()
        update_lock = self.data / 'update.lock'
        update_lock.mkdir()
        self.run_auto()
        self.assertTrue(update_lock.is_dir())
        self.assertFalse((self.data / 'last_auto_attempt').exists())
        self.assertEqual(self.calls(), [])

    def test_bad_timestamp_and_failed_write_do_not_start(self):
        for value in ('', '08', 'bad', '2147483648', '99999999999999999999'):
            with self.subTest(value=value):
                (self.data / 'last_auto_ts').write_text(value)
                result = self.run_auto()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((self.data / 'last_auto_ts').read_text(), value)
                self.assertEqual(self.calls(), [])
        (self.data / 'last_auto_ts').write_text('1\n')
        self.fake('mv', 'exit 1\n')
        result = self.run_auto()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [])
        self.assertEqual((self.data / 'last_auto_ts').read_text(), '1\n')

    def test_clock_rollback_does_not_cause_retry(self):
        (self.data / 'last_auto_attempt').write_text('100001\n')
        self.run_auto()
        self.assertEqual(self.calls(), [])

    def test_concurrent_guards_only_schedule_once(self):
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(lambda _: self.run_auto(), range(2)))
        self.assertEqual(self.calls(), ['spawn'])
        self.assertEqual((self.data / 'last_auto_ts').read_text(), '1\n')

    def test_initial_schedule_does_not_claim_success(self):
        (self.data / 'last_auto_ts').unlink()
        self.assertEqual(self.run_auto().returncode, 0)
        self.assertFalse((self.data / 'last_auto_ts').exists())
        self.assertEqual((self.data / 'auto_start_ts').read_text(), '100000\n')
        self.assertEqual(self.calls(), [])
        self.clock.write_text('186400\n')
        self.assertEqual(self.run_auto().returncode, 0)
        self.assertEqual(self.calls(), ['spawn'])
        self.assertFalse((self.data / 'last_auto_ts').exists())

    def test_leading_zero_period_is_compatible(self):
        self.assertEqual(self.run_auto(TEST_PERIOD='00').returncode, 0)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.run_auto(TEST_PERIOD='01').returncode, 0)
        self.assertEqual(self.calls(), ['spawn'])


if __name__ == '__main__':
    unittest.main()
