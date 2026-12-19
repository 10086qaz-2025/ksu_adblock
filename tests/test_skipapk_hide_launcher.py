import os
import pathlib
import subprocess
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'skipapk.sh'


class HideLauncherTest(unittest.TestCase):
    def test_user_package_and_disable_outcomes(self):
        cases = [
            ('invalid user', 'bad', '0', 'package:io.ksuadblock.skip', '0', '', '0', False, 1),
            ('failed user query', '10', '1', 'package:io.ksuadblock.skip', '0', '', '0', False, 1),
            ('package missing', '10', '0', 'package:io.ksuadblock.skip.extra', '0', '', '0', False, 2),
            ('package query failed', '10', '0', 'package:io.ksuadblock.skip', '1', '', '0', False, 2),
            ('disable failed', '10', '0', 'package:io.ksuadblock.skip', '0', 'Error', '1', False, 3),
            ('disable unconfirmed', '10', '0', 'package:io.ksuadblock.skip', '0', 'unknown', '0', False, 3),
            ('success', '10', '0', 'package:io.ksuadblock.skip', '0',
             'Component {io.ksuadblock.skip/io.ksuadblock.skip.MainActivity} new state: disabled-user', '0', True, 3),
        ]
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
                          'printf "%s\\n" "$USER_OUTPUT"\nexit "$USER_EXIT"\n')
            am.chmod(0o755)
            pm = bindir / 'pm'
            pm.write_text('#!/bin/sh\nprintf "pm %s\\n" "$*" >> "$CALL_LOG"\n'
                          'if [ "$1" = list ]; then printf "%s\\n" "$PACKAGES"; exit "$LIST_EXIT"; fi\n'
                          'printf "%s\\n" "$DISABLE_OUTPUT"; exit "$DISABLE_EXIT"\n')
            pm.chmod(0o755)
            for name, user, user_exit, packages, list_exit, output, disable_exit, success, calls in cases:
                with self.subTest(name=name):
                    log.unlink(missing_ok=True)
                    env = dict(os.environ, PATH=str(bindir) + os.pathsep + os.environ['PATH'],
                               ADB_DATA=str(root / 'data'), CALL_LOG=str(log), USER_OUTPUT=user,
                               USER_EXIT=user_exit, PACKAGES=packages, LIST_EXIT=list_exit,
                               DISABLE_OUTPUT=output, DISABLE_EXIT=disable_exit)
                    result = subprocess.run(['sh', str(script), 'hide-launcher'], env=env,
                                            capture_output=True, text=True)
                    self.assertEqual(result.returncode == 0, success, result.stdout)
                    actual = log.read_text().splitlines()
                    expected = ['am get-current-user',
                                'pm list packages --user 10 io.ksuadblock.skip',
                                'pm disable-user --user 10 io.ksuadblock.skip/.MainActivity']
                    self.assertEqual(actual, expected[:calls])
                    if success:
                        self.assertEqual(result.stdout.strip(), 'hidden')


if __name__ == '__main__':
    unittest.main()
