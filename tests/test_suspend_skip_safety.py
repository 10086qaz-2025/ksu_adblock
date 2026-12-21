"""Isolated regression tests for hosts and skip state independence.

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
        (self.module / 'system/etc').mkdir(parents=True)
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
printf '%s\\n' "$1" >> "$MOCK_ROOT/skip-calls"
case "$1" in
 setoff) : > "$ADB_EXT/skip_off" ;;
 unsetoff) rm -f "$ADB_EXT/skip_off" ;;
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

    def run_action(self, action, *args):
        return subprocess.run(['sh', str(self.script), action, *args],
                              env=dict(self.env, MOCK_SKIP='regular', ADB_NO_MOUNT='1'),
                              capture_output=True, text=True, timeout=10)

    def test_actions_preserve_marker_and_skip_data(self):
        for action in ('enable', 'disable', 'suspend', 'unsuspend', 'rollback'):
            for marker in (False, True):
                for state in ('normal', 'disabled', 'suspended'):
                    with self.subTest(action=action, marker=marker, state=state):
                        for path in self.data.iterdir():
                            if path.is_file(): path.unlink()
                        (self.data / 'skip_independent').touch()
                        off = self.ext / 'skip_off'
                        off.unlink(missing_ok=True)
                        if marker: off.write_text('historical pause\n')
                        if state == 'disabled': (self.data / 'disabled').touch()
                        if state == 'suspended':
                            (self.data / 'suspended').touch()
                            (self.data / 'paused').touch()
                            (self.data / 'suspend.until').write_text('123\n')
                        (self.data / 'hosts.prev').write_text('127.0.0.1 localhost\n')
                        (self.data / 'hosts.full').write_text('127.0.0.1 localhost\n')
                        rules = self.ext / 'rules.json'
                        rules.write_text('original rules\n')
                        before = off.stat().st_mtime_ns if marker else None
                        self.run_action(action, '1')
                        self.assertEqual(off.exists(), marker)
                        if marker:
                            self.assertEqual(off.read_text(), 'historical pause\n')
                            self.assertEqual(off.stat().st_mtime_ns, before)
                        self.assertEqual(rules.read_text(), 'original rules\n')

    def test_conflicting_mount_stops_before_skip(self):
        (self.fake / 'proc/self/mountinfo').write_text(
            '1 0 0:1 / / rw - tmpfs tmpfs rw\n'
            f'2 1 0:2 / {self.fake}/system/etc/hosts rw - tmpfs tmpfs rw\n')
        result = self.run_action('suspend', '1')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertFalse((self.ext / 'skip_off').exists())

    def test_legacy_suspend_and_disable_set_marker(self):
        for action in ('suspend', 'disable'):
            with self.subTest(action=action):
                (self.ext / 'skip_off').unlink(missing_ok=True)
                (self.root / 'skip-calls').unlink(missing_ok=True)
                result = self.run_action(action, '1')
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertTrue((self.ext / 'skip_off').is_file())
                self.assertIn('setoff', (self.root / 'skip-calls').read_text())

    def test_invalid_independent_marker_fails_without_touching_data(self):
        marker = self.data / 'skip_independent'
        for kind in ('nonempty', 'symlink', 'dangling', 'directory'):
            for action in ('enable', 'disable', 'suspend', 'unsuspend', 'rollback'):
                with self.subTest(kind=kind, action=action):
                    if marker.is_symlink() or marker.is_file(): marker.unlink()
                    elif marker.is_dir(): marker.rmdir()
                    if kind == 'nonempty': marker.write_text('bad')
                    elif kind == 'symlink': marker.symlink_to(self.root / 'target')
                    elif kind == 'dangling': marker.symlink_to(self.root / 'absent')
                    else: marker.mkdir()
                    off = self.ext / 'skip_off'
                    off.write_text('keep')
                    calls = self.root / 'skip-calls'
                    calls.unlink(missing_ok=True)
                    result = self.run_action(action, '1')
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('状态未知', result.stderr)
                    self.assertEqual(off.read_text(), 'keep')
                    self.assertFalse(calls.exists())

    def test_boot_preserves_marker_for_all_hosts_states(self):
        source = (SOURCE.parent.parent / 'service.sh').read_text()
        source = source.replace('DATA=/data/adb/ksu_adblock', 'DATA="$ADB_DATA"')
        source += '\nwait\n'
        service = self.module / 'service.sh'
        service.write_text(source)
        # Replace all boot collaborators with inert mocks, including package operations.
        for name in ('adblock', 'spawn', 'skipapk'):
            (self.scripts / (name + '.sh')).write_text(
                '#!/bin/sh\nprintf "%s %s\\n" "${0##*/}" "$*" >> "$MOCK_ROOT/boot-calls"\n')
        for name, body in {'getprop': 'echo 1', 'pm': 'echo package:io.ksuadblock.skip',
                           'sleep': ':'}.items():
            path = self.bin / name
            path.write_text('#!/bin/sh\n' + body + '\n')
            path.chmod(0o755)
        rules = self.ext / 'rules.json'
        rules.write_text('original rules\n')
        for mode in ('independent', 'legacy', 'invalid'):
          for state in ('normal', 'disabled', 'suspended'):
            for marker in (False, True):
                with self.subTest(mode=mode, state=state, marker=marker):
                    for name in ('disabled', 'suspended', 'paused'):
                        (self.data / name).unlink(missing_ok=True)
                    independent = self.data / 'skip_independent'
                    independent.unlink(missing_ok=True)
                    if mode == 'independent': independent.touch()
                    if mode == 'invalid': independent.write_text('bad')
                    if state != 'normal': (self.data / state).touch()
                    off = self.ext / 'skip_off'
                    off.unlink(missing_ok=True)
                    if marker: off.write_text('historical pause\n')
                    before = off.stat().st_mtime_ns if marker else None
                    calls = self.root / 'boot-calls'
                    calls.unlink(missing_ok=True)
                    result = subprocess.run(['sh', str(service)], env=self.env,
                                            capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(off.exists(), marker)
                    if marker:
                        self.assertEqual(off.read_text(), 'historical pause\n')
                        self.assertEqual(off.stat().st_mtime_ns, before)
                    self.assertEqual(rules.read_text(), 'original rules\n')
                    if mode == 'legacy':
                        expected = 'unsetoff' if state == 'normal' else 'setoff'
                        self.assertIn('skipapk.sh ' + expected, calls.read_text())
                    else:
                        self.assertNotIn('setoff', calls.read_text())
                        self.assertNotIn('unsetoff', calls.read_text())
                        if mode == 'invalid': self.assertIn('状态未知', result.stderr)


if __name__ == '__main__':
    unittest.main()
