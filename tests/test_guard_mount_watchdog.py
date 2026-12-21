import os
from pathlib import Path
import subprocess
import tempfile
import unittest

GUARD = Path(__file__).resolve().parents[1] / 'scripts/guard.sh'

class MountWatchdogTest(unittest.TestCase):
    def test_paused_disabled_suspended_or_unknown_marker_never_remounts(self):
        source = GUARD.read_text()
        body = source.split('mount_watchdog() {', 1)[1].split('\n}\n', 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp)
            calls = data / 'calls'
            program = ('DATA=$TEST_DATA\nMODDIR=/module\n'
                       'glog() { echo log >> "$TEST_CALLS"; }\n'
                       'sh() { echo command >> "$TEST_CALLS"; }\n'
                       'mount_watchdog() {' + body + '\n}\nmount_watchdog\n')
            env = dict(os.environ, TEST_DATA=str(data), TEST_CALLS=str(calls))
            for flag in ('disabled', 'paused', 'suspended'):
                for kind in ('file', 'dangling-link', 'directory'):
                    with self.subTest(flag=flag, kind=kind):
                        item = data / flag
                        if kind == 'file': item.touch()
                        elif kind == 'directory': item.mkdir()
                        else: item.symlink_to(data / 'unknown')
                        subprocess.run(['sh', '-c', program], env=env, check=True, timeout=5)
                        self.assertFalse(calls.exists())
                        if kind == 'directory': item.rmdir()
                        else: item.unlink()

    def test_mismatched_visible_mount_logs_once_without_repeated_bind(self):
        source = GUARD.read_text()
        body = source.split('mount_watchdog() {', 1)[1].split('\n}\n', 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp)
            live = data / 'system/etc/hosts'
            live.parent.mkdir(parents=True)
            live.write_text('old\n')
            (data / 'hosts.full').write_text('new rules with different length\n')
            info = data / 'mountinfo'
            info.write_text('1 1 0:1 / / rw - ext4 root rw\n2 1 0:2 / /system/etc/hosts rw - ext4 old rw\n')
            calls = data / 'calls'
            # Keep the mountinfo selector literal while redirecting actual file reads.
            body = body.replace('/system/etc/hosts', str(live))
            body = body.replace('$5=="' + str(live) + '"', '$5=="/system/etc/hosts"')
            body = body.replace('/proc/self/mountinfo', str(info))
            program = ('DATA=$TEST_DATA\nMODDIR=/module\n'
                       'glog() { printf "log:%s\\n" "$*" >> "$TEST_CALLS"; }\n'
                       'sh() { echo mount >> "$TEST_CALLS"; }\n'
                       'mount_watchdog() {' + body + '\n}\nmount_watchdog; mount_watchdog\n')
            env = dict(os.environ, TEST_DATA=str(data), TEST_CALLS=str(calls))
            subprocess.run(['sh', '-c', program], env=env, check=True, timeout=5)
            lines = calls.read_text().splitlines()
            self.assertEqual(len(lines), 1)
            self.assertIn('长度不同', lines[0])
            self.assertEqual(live.read_text(), 'old\n')

if __name__ == '__main__':
    unittest.main()
