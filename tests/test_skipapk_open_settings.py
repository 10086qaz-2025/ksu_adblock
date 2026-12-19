import os
import pathlib
import subprocess
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'skipapk.sh'


class OpenSettingsTest(unittest.TestCase):
    def test_open_settings_success_and_failures(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            script = root / 'module/scripts/skipapk.sh'
            script.parent.mkdir(parents=True)
            source = SCRIPT.read_text()
            for prefix in ('/data', '/system', '/sdcard', '/storage'):
                source = source.replace(prefix, str(root / ('shadow-' + prefix[1:])))
            script.write_text(source)
            bindir = root / 'bin'
            bindir.mkdir()
            log = root / 'calls'
            am = bindir / 'am'
            am.write_text('#!/bin/sh\nprintf "am %s\\n" "$*" >> "$CALL_LOG"\n'
                          'printf "%s\\n" "$AM_OUTPUT"\nexit "$AM_EXIT"\n')
            am.chmod(0o755)
            settings = bindir / 'settings'
            settings.write_text('#!/bin/sh\nprintf "settings %s\\n" "$*" >> "$CALL_LOG"\nexit 1\n')
            settings.chmod(0o755)
            for status, output, success in [
                ('0', 'Starting: Intent', True),
                ('1', 'permission denied', False),
                ('0', 'Error: Activity not started', False),
                ('0', 'Error type 3', False),
                ('0', 'Permission Denial: not allowed', False),
            ]:
                log.unlink(missing_ok=True)
                env = dict(os.environ, PATH=str(bindir) + os.pathsep + os.environ['PATH'],
                           ADB_DATA=str(root / 'data'), CALL_LOG=str(log),
                           AM_OUTPUT=output, AM_EXIT=status)
                result = subprocess.run(['sh', str(script), 'open-settings'], env=env,
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode == 0, success, result.stdout)
                self.assertTrue(result.stdout.startswith('opened' if success else 'fail:open-settings:'))
                self.assertEqual(log.read_text(),
                                 'am start -a android.settings.ACCESSIBILITY_SETTINGS\n')


if __name__ == '__main__':
    unittest.main()
