import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ResumeConflicts(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        (self.mod / 'rules').mkdir()
        (self.mod / 'system/etc').mkdir(parents=True)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.live = self.root / 'live-hosts'
        self.live.write_text('other module\n' + ''.join(f'0.0.0.0 other{i}\n' for i in range(20)))
        self.mounts = self.root / 'mounts'
        self.mounts.write_text('')
        self.mountinfo = self.root / 'mountinfo'
        self.mountinfo.write_text('1 0 8:1 / / rw - ext4 /dev/root rw\n')
        script = (ROOT / 'scripts/adblock.sh').read_text()
        script = script.replace('/system/etc/hosts', str(self.live))
        script = script.replace('/proc/mounts', str(self.mounts))
        script = script.replace('/proc/self/mountinfo', str(self.mountinfo))
        script = script.replace('/proc/$_fp/cmdline', str(self.root / 'fgwatch-cmdline'))
        script = script.replace('/data/', str(self.root / 'android-data') + '/')
        (self.mod / 'scripts/adblock.sh').write_text(script)
        (self.mod / 'scripts/skipapk.sh').write_text('#!/bin/sh\necho "$1" >> "$ADB_DATA/skip-calls"\nexit "${SKIP_FAIL:-0}"\n')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        for name, body in {
            'mount': '[ "${MOUNT_FAIL:-0}" = 0 ] || exit 1\ncp "$ADB_HOSTS" "$LIVE" && printf "8 1 8:1 /module-hosts %s ro - ext4 /dev/root ro\\n" "$LIVE" >> "$INFO"',
            'umount': 'exit 0',
            'sleep': 'exit 0',
        }.items():
            f = self.bin / name
            f.write_text('#!/bin/sh\n' + body + '\n')
            f.chmod(0o755)
        self.hosts = self.mod / 'system/etc/hosts'
        self.hosts.write_text('clean\n')
        (self.data / 'hosts.full').write_text('# ksu_adblock\n0.0.0.0 module.example\n')
        self.env = dict(os.environ, ADB_DATA=str(self.data), ADB_HOSTS=str(self.hosts),
                        LIVE=str(self.live), INFO=str(self.mountinfo), PATH=str(self.bin) + ':' + os.environ['PATH'])

    def tearDown(self):
        self.tmp.cleanup()

    def run_ab(self, *args, **env):
        return subprocess.run(['sh', str(self.mod / 'scripts/adblock.sh'), *args],
                              env=dict(self.env, **env), capture_output=True, text=True)

    def suspended(self):
        (self.data / 'suspended').touch()
        (self.data / 'paused').touch()
        (self.data / 'suspend.until').write_text('1\n')

    def test_other_module_content_is_not_resume_success(self):
        result = self.run_ab('resume', MOUNT_FAIL='1')
        self.assertNotEqual(result.returncode, 0)

    def test_failed_mount_retains_suspend_for_retry(self):
        self.suspended()
        result = self.run_ab('unsuspend', MOUNT_FAIL='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'suspend.until').exists())
        self.assertEqual(self.run_ab('unsuspend').returncode, 0)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertIn('unsetoff', (self.data / 'skip-calls').read_text())

    def test_unknown_foreground_does_not_guess(self):
        self.suspended()
        (self.data / 'excluded_apps.txt').write_text('com.example.app\n')
        result = self.run_ab('unsuspend')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('未知', result.stderr)
        self.assertTrue((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'paused').exists())

    def test_skip_failure_retains_suspend(self):
        self.suspended()
        result = self.run_ab('unsuspend', SKIP_FAIL='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('不确定', result.stderr)
        self.assertTrue((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'paused').exists())

    def test_guard_resume_cannot_cancel_timed_pause(self):
        self.suspended()
        result = self.run_ab('resume')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'paused').exists())

    def test_state_lock_contention_is_bounded_and_safe(self):
        self.suspended()
        boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        (self.data / ('state.lock.' + boot)).mkdir()
        result = self.run_ab('unsuspend')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('状态锁', result.stderr)
        self.assertTrue((self.data / 'suspended').exists())

    def test_forced_user_resume_ignores_unknown_foreground(self):
        # 用户点「立即恢复拦截」= 明确要求恢复；排除列表在前台状态未知时不能永远卡住。
        self.suspended()
        (self.data / 'excluded_apps.txt').write_text('com.example.app\n')
        result = self.run_ab('unsuspend', ADB_FORCE_RESUME='1')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertFalse((self.data / 'paused').exists())
        self.assertIn('module.example', self.live.read_text())

    def test_expired_automatic_resume_ignores_unknown_foreground(self):
        # 到期自动恢复：前台未知不能一直保持暂停；恢复完整拦截，等监听器下次事件。
        self.suspended()
        (self.data / 'excluded_apps.txt').write_text('com.example.app\n')
        result = self.run_ab('unsuspend', ADB_AUTOMATIC_RESUME='1')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'paused').exists() == False)

    def test_expired_automatic_resume_keeps_exclusion_when_watcher_reports(self):
        self.suspended()
        (self.data / 'excluded_apps.txt').write_text('com.example.app\n')
        (self.data / 'foreground.pkg').write_text('com.example.app\n')
        (self.data / 'fgwatch.pid').write_text(str(os.getpid()) + '\n')
        (self.root / 'fgwatch-cmdline').write_text('/scripts/fgwatch.sh\n')
        result = self.run_ab('unsuspend', ADB_AUTOMATIC_RESUME='1')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'paused').exists())
        self.assertNotIn('module.example', self.live.read_text())

    def test_excluded_foreground_keeps_clean_paused_state(self):
        self.suspended()
        (self.data / 'excluded_apps.txt').write_text('com.example.app\n')
        (self.data / 'foreground.pkg').write_text('com.example.app\n')
        (self.data / 'fgwatch.pid').write_text(str(os.getpid()) + '\n')
        (self.root / 'fgwatch-cmdline').write_text('/scripts/fgwatch.sh\n')
        result = self.run_ab('unsuspend')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'paused').exists())
        self.assertNotIn('module.example', self.live.read_text())

    def test_automatic_resume_with_future_deadline_does_not_unmount(self):
        import time
        self.suspended()
        (self.data / 'suspend.until').write_text(str(int(time.time()) + 3600) + '\n')
        self.mountinfo.write_text(self.mountinfo.read_text() +
                                  f'2 1 0:1 {self.hosts} {self.live} rw - ext4 /dev/root rw\n')
        umount = self.bin / 'umount'
        umount.write_text('#!/bin/sh\nprintf "%s\\n" "$@" >> "$UMOUNT_LOG"\nexit 0\n')
        umount.chmod(0o755)
        log = self.root / 'umount.log'
        result = self.run_ab('unsuspend', ADB_AUTOMATIC_RESUME='1', UMOUNT_LOG=str(log))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(log.exists(), 'automatic resume must validate before unmount')
        self.assertTrue((self.data / 'suspended').exists())

    def test_suspend_schedules_one_shot_auto_resume(self):
        clean = '127.0.0.1 localhost\n::1 localhost ip6-localhost\n'
        self.live.write_text(clean)
        (self.data / 'skip_independent').touch()
        spawn = self.mod / 'scripts' / 'spawn.sh'
        spawn.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "' + str(self.root / 'spawn.log') + '"\nexit 0\n')
        spawn.chmod(0o755)
        result = self.run_ab('suspend', '15')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('suspended=15', result.stdout)
        self.assertTrue((self.data / 'suspend.until').exists())
        args = (self.root / 'spawn.log').read_text()
        self.assertIn('ADB_AUTOMATIC_RESUME=1', args)
        self.assertIn('unsuspend', args)


if __name__ == '__main__':
    unittest.main()
