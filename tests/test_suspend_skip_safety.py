"""Isolated regression tests for suspend's skip_off verification.

The executed script is a temporary copy with Android absolute paths redirected;
all Android commands and the skip component are mocks, not device operations.
"""
import os
import pathlib
import re
import subprocess
import tempfile
import unittest


SOURCE = pathlib.Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'


class SuspendSkipSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.module = self.root / 'module'
        self.scripts = self.module / 'scripts'
        self.scripts.mkdir(parents=True)
        self.data = self.root / 'state'
        self.data.mkdir()
        self.ext = self.root / 'external'
        self.ext.mkdir()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.fake = self.root / 'android'
        for directory in ('proc/self', 'proc/sys/kernel/random', 'system/etc', 'dev'):
            (self.fake / directory).mkdir(parents=True, exist_ok=True)
        (self.fake / 'dev/null').touch()
        (self.fake / 'proc/self/mountinfo').write_text('1 0 0:1 / / rw - tmpfs tmpfs rw\n')
        (self.fake / 'proc/sys/kernel/random/boot_id').write_text('1234\n')

        text = SOURCE.read_text()
        # Longest prefix first. Both shell paths and mountinfo AWK comparisons
        # are redirected consistently; the fixture retains a normal root row.
        text = re.sub(r'(?<![A-Za-z0-9_./-])/(?:system_ext|system|data|sdcard|proc|dev|etc)(?=/|\b)',
                      lambda match: str(self.fake) + match.group(), text)
        self.script = self.scripts / 'adblock.sh'
        self.script.write_text(text)
        (self.scripts / 'skipapk.sh').write_text('''#!/bin/sh
case "$MOCK_SKIP" in
 regular) : > "$ADB_EXT/skip_off" ;;
 symlink) ln -s "$MOCK_ROOT/target" "$ADB_EXT/skip_off" ;;
 missing) : ;;
 *) exit 2 ;;
esac
exit 0
''')
        (self.root / 'target').touch()
        # Ensure no system tools capable of Android/network/mount changes run.
        for name in ('mount', 'umount', 'pm', 'cmd', 'ndc', 'getprop', 'setprop',
                     'curl', 'wget', 'nsenter', 'iptables', 'ip6tables'):
            mock = self.bin / name
            mock.write_text('#!/bin/sh\nprintf "%s\\n" "$(basename "$0") $*" >> "$MOCK_ROOT/calls"\nexit 1\n')
            mock.chmod(0o755)
        busybox = self.bin / 'busybox'
        busybox.write_text('#!/bin/sh\n[ "$1" = awk ] || exit 1\nshift\nexec awk "$@"\n')
        busybox.chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.defpath,
                        ADB_DATA=str(self.data), ADB_EXT=str(self.ext),
                        MOCK_ROOT=str(self.root))

    def run_suspend(self, mode):
        return subprocess.run(['sh', str(self.script), 'suspend', '1'],
                              env=dict(self.env, MOCK_SKIP=mode),
                              capture_output=True, text=True, timeout=10)

    def check_partial_failure(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('可能已改变', result.stderr)
        self.assertTrue((self.data / 'suspended').is_file())
        self.assertTrue((self.data / 'paused').is_file())
        self.assertTrue((self.data / 'suspend.until').is_file())
        self.assertNotIn('suspended=', result.stdout)

    def test_false_success_without_marker_is_failure(self):
        self.check_partial_failure(self.run_suspend('missing'))
        self.assertFalse((self.ext / 'skip_off').exists())

    def test_symlink_marker_is_not_success(self):
        self.check_partial_failure(self.run_suspend('symlink'))
        self.assertTrue((self.ext / 'skip_off').is_symlink())

    def test_regular_marker_with_clear_mount_succeeds(self):
        result = self.run_suspend('regular')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('suspended=1', result.stdout)
        self.assertTrue((self.ext / 'skip_off').is_file())
        self.assertFalse((self.ext / 'skip_off').is_symlink())
        self.assertTrue((self.data / 'paused').is_file())
        self.assertTrue((self.data / 'suspended').is_file())

    def test_conflicting_mount_stops_before_skip(self):
        (self.fake / 'proc/self/mountinfo').write_text(
            '1 0 0:1 / / rw - tmpfs tmpfs rw\n'
            f'2 1 0:2 / {self.fake}/system/etc/hosts rw - tmpfs tmpfs rw\n')
        result = self.run_suspend('regular')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertFalse((self.ext / 'skip_off').exists())


if __name__ == '__main__':
    unittest.main()
