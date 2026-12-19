import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'


class MountOwnershipSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.hosts = self.root / 'hosts'
        self.hosts.write_text('new rules\n')
        self.live = self.root / 'system/etc/hosts'
        self.live.parent.mkdir(parents=True)
        self.live.write_text('foreign rules\n')
        self.info = self.root / 'mountinfo'
        self.root_record = '1 1 0:1 / / rw - ext4 /dev/root rw\n'
        self.info.write_text(self.root_record)
        source = SOURCE.read_text()
        start = source.index('mount_clear() {')
        end = source.index('\n}\n\n# 重建锁', start) + 3
        self.functions = source[start:end].replace('/proc/self/mountinfo', str(self.info))
        self.functions = self.functions.replace('/system/etc/hosts', '@HOSTS@')
        self.functions = self.functions.replace('/system/etc', '@ETC@')
        self.functions = self.functions.replace('@HOSTS@', str(self.live))
        self.functions = self.functions.replace('@ETC@', str(self.live.parent))
        self.env = dict(os.environ, DATA=str(self.data), HOSTS=str(self.hosts), AWK='awk')

    def run_function(self, name='mount_now'):
        program = '''
mount() { printf 'mount\\n' >> "$DATA/calls"; return "${MOUNT_RESULT:-0}"; }
umount() { printf 'umount\\n' >> "$DATA/calls"; return 0; }
flush_dns() { :; }
''' + self.functions + '\n' + name + '\n'
        return subprocess.run(['sh', '-c', program], env=self.env,
                              text=True, capture_output=True)

    def calls(self):
        path = self.data / 'calls'
        return path.read_text() if path.exists() else ''

    def test_unknown_file_and_directory_mounts_are_not_touched(self):
        for target in (self.live, self.live.parent):
            with self.subTest(target=target):
                self.info.write_text(self.root_record + f'2 1 0:2 / {target} rw - overlay foreign rw\n')
                result = self.run_function()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('归属未知', result.stderr)
                self.assertEqual(self.live.read_text(), 'foreign rules\n')
                self.assertEqual(self.calls(), '')

    def test_no_mount_permits_bind(self):
        result = self.run_function()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), 'mount\n')

    def test_bind_failure_does_not_fall_back_to_overlay(self):
        self.env['MOUNT_RESULT'] = '1'
        result = self.run_function()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), 'mount\n')
        self.assertFalse((self.data / 'ov').exists())

    def test_missing_or_malformed_mountinfo_fails_closed(self):
        for contents in (None, '', 'garbage\n', self.root_record + 'bad\n'):
            with self.subTest(contents=contents):
                if contents is None:
                    self.info.unlink(missing_ok=True)
                else:
                    self.info.write_text(contents)
                self.assertNotEqual(self.run_function().returncode, 0)
                self.assertEqual(self.calls(), '')

    def test_disabled_does_not_unmount(self):
        (self.data / 'disabled').touch()
        self.info.write_text(self.root_record + f'2 1 0:2 / {self.live} rw - ext4 x rw\n')
        self.assertNotEqual(self.run_function().returncode, 0)
        self.assertEqual(self.calls(), '')

    def test_replacement_does_not_modify_hard_link(self):
        source = SOURCE.read_text()
        start = source.index('write_hosts() {')
        end = source.index('\n}\n', start) + 3
        other = self.root / 'other-module-file'
        self.hosts.write_text('old shared inode\n')
        os.link(self.hosts, other)
        new = self.root / 'new'
        new.write_text('new rules\n')
        command = source[start:end] + '\nwrite_hosts "$1"\n'
        result = subprocess.run(['sh', '-c', command, 'test', str(new)],
                                env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(other.read_text(), 'old shared inode\n')
        self.assertEqual(self.hosts.read_text(), 'new rules\n')

    def test_no_automatic_unmount_or_overlay_removal(self):
        text = SOURCE.read_text()
        self.assertNotIn('umount /system/etc/hosts', text)
        self.assertNotIn('umount -l /system/etc/hosts', text)
        self.assertNotIn('rm -rf "$DATA/ov"', text)
        for branch in ('pause', 'resume', 'suspend', 'disable', 'rollback', 'repair'):
            start = text.index('  ' + branch + ')')
            self.assertIn('mount_clear ||', text[start:start + 1000])

    def test_actions_refuse_conflict_before_changing_state(self):
        text = SOURCE.read_text()
        start = text.index('mount_clear() {')
        end = text.index('\n}\n', start) + 3
        check = text[start:end].replace('/proc/self/mountinfo', str(self.info))
        check = check.replace('/system/etc/hosts', '@HOSTS@').replace('/system/etc', '@ETC@')
        check = check.replace('@HOSTS@', str(self.live)).replace('@ETC@', str(self.live.parent))
        self.info.write_text(self.root_record + f'2 1 0:2 / {self.live} rw - ext4 x rw\n')
        (self.data / 'hosts.prev').write_text('previous\n')
        (self.data / 'hosts.full').write_text('current\n')
        (self.data / 'suspend.until').write_text('123\n')
        for branch, next_branch in (('pause', 'resume'), ('resume', 'status'), ('suspend', 'unsuspend'), ('disable', 'auto'),
                                    ('rollback', 'pause'), ('repair', 'conflicts')):
            with self.subTest(branch=branch):
                start = text.index('  ' + branch + ')')
                if branch == 'repair':
                    # 只运行入口护栏，其余修复涉及无关服务。
                    fragment = text[start:text.index('\n', text.index('mount_clear ||', start))]
                    fragment += '\n    ;;\n'
                else:
                    fragment = text[start:text.index('  ' + next_branch + ')', start)]
                program = 'umount() { echo umount >> "$DATA/calls"; }\n' + check
                program += '\ncase "$1" in\n' + fragment + '\nesac\n'
                result = subprocess.run(['sh', '-c', program, 'test', branch],
                                        env=self.env, text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assertIn('归属未知', result.stderr)
                self.assertEqual(self.calls(), '')
                self.assertFalse((self.data / 'disabled').exists())
                self.assertFalse((self.data / 'suspended').exists())
                self.assertFalse((self.data / 'paused').exists())
                self.assertEqual((self.data / 'suspend.until').read_text(), '123\n')
                self.assertEqual((self.data / 'hosts.full').read_text(), 'current\n')


if __name__ == '__main__':
    unittest.main()
