import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts/unlock-quark.sh'
SPLASH = SCRIPT.parent / 'splash.sh'


class UnlockQuarkSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.scripts = self.root / 'module/scripts'
        self.scripts.mkdir(parents=True)
        shutil.copy(SCRIPT, self.scripts / 'unlock-quark.sh')
        self.data = self.root / 'state'
        self.data.mkdir()
        self.log = self.root / 'calls'
        self.env = dict(os.environ, ADB_DATA=str(self.data), CALL_LOG=str(self.log))
        (self.scripts / 'splash.sh').write_text('''#!/bin/sh
printf '%s\\n' "$*" >> "$CALL_LOG"
[ ! -d "$ADB_DATA/.splash.lock" ] || exit 1
[ ! -f "$ADB_DATA/fail" ] || exit 1
''')

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self):
        return subprocess.run(['sh', str(self.scripts / 'unlock-quark.sh')],
                              env=self.env, capture_output=True, text=True)

    def test_unregistered_untouched(self):
        other = self.root / 'unregistered'
        other.write_text('private')
        other.chmod(0o400)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(other.read_text(), 'private')
        self.assertEqual(other.stat().st_mode & 0o777, 0o400)
        self.assertFalse(self.log.exists())

    def test_legacy_and_pending_are_retained(self):
        done = self.data / 'pathlock_done.txt'
        done.write_text('/data/data/com.quark.browser/cache/a\n')
        pending = self.data / 'pathlock.pending'
        pending.write_text('uncertain')
        splash = self.data / 'splash_locked.list'
        splash.write_text('com.quark.browser cache/old\n')
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('人工核查', result.stderr)
        self.assertTrue(done.read_text())
        self.assertEqual(pending.read_text(), 'uncertain')
        self.assertEqual(splash.read_text(), 'com.quark.browser cache/old\n')
        self.assertFalse(self.log.exists())

    def test_new_splash_only_and_failure_keeps_records(self):
        record = 'com.quark.browser cache/ad S 1:42\nother.pkg cache/ad S 1:43\n'
        state = self.data / 'splash_locked.list'
        state.write_text(record)
        (self.data / '.splash.lock').mkdir()
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state.read_text(), record)
        self.assertEqual(self.log.read_text(), 'unlock-owned com.quark.browser cache/ad\n')

    def test_duplicate_legacy_never_delegated(self):
        state = self.data / 'splash_locked.list'
        state.write_text('com.quark.browser cache/ad S 1:42\ncom.quark.browser cache/ad\n')
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertFalse(self.log.exists())

    def test_success_delegates_exact_record(self):
        (self.data / 'splash_locked.list').write_text('com.quark.browser cache/ad W 1:42\n')
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.log.read_text(), 'unlock-owned com.quark.browser cache/ad\n')

    def real_splash(self, *args):
        return subprocess.run(['sh', str(SPLASH), *args], env=self.env,
                              capture_output=True, text=True)

    def test_real_owned_refuses_legacy_and_duplicate(self):
        state = self.data / 'splash_locked.list'
        for record in ('com.quark.browser cache/ad\n',
                       'com.quark.browser cache/ad S 1:42\n'
                       'com.quark.browser cache/ad S 1:42\n'):
            with self.subTest(record=record):
                state.write_text(record)
                result = self.real_splash('unlock-owned', 'com.quark.browser', 'cache/ad')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(state.read_text(), record)

    def test_real_owned_lock_conflict(self):
        state = self.data / 'splash_locked.list'
        record = 'com.quark.browser cache/ad S 1:42\n'
        state.write_text(record)
        (self.data / '.splash.lock').mkdir()
        result = self.real_splash('unlock-owned', 'com.quark.browser', 'cache/ad')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state.read_text(), record)

    def test_replaced_after_outer_check_refused_under_lock(self):
        state = self.data / 'splash_locked.list'
        state.write_text('com.quark.browser cache/ad S 1:42\n')
        wrapper = self.scripts / 'splash.sh'
        wrapper.write_text('''#!/bin/sh
printf '%s\\n' 'com.quark.browser cache/ad' > "$ADB_DATA/splash_locked.list"
exec sh "$REAL_SPLASH" "$@"
''')
        self.env['REAL_SPLASH'] = str(SPLASH)
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state.read_text(), 'com.quark.browser cache/ad\n')


if __name__ == '__main__':
    unittest.main()
