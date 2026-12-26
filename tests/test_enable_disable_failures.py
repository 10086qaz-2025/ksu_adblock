import os
import pathlib
import subprocess
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'


class SwitchFailureTests(unittest.TestCase):
    def run_switch(self, action, *, disabled=False, build=0, mount=0,
                    apk=0, mounted=False, unmount=0, suspended=False, clean=0,
                    content_owned=0):
        source = SCRIPT.read_text()
        branches = source[source.index('  enable)\n'):source.index('  auto)')]
        with tempfile.TemporaryDirectory() as temp:
            root = pathlib.Path(temp)
            (root / 'ext').mkdir()
            if disabled:
                (root / 'disabled').touch()
            if suspended:
                (root / 'suspended').touch()
            mounts = root / 'mounts'
            mounts.write_text('src /system/etc/hosts bind rw 0 0\n' if mounted else '')
            branches = branches.replace('/proc/mounts', str(mounts))
            shell = '''
build() { return "$BUILD_RESULT"; }
mount_clear() { [ ! -s "$MOUNTS" ]; }
mount_clear_or_own() { [ ! -s "$MOUNTS" ]; }
own_hosts_mount_source() { return 1; }
hosts_content_owned() { [ "$CONTENT_OWNED" = 1 ]; }
mount_now() { echo mount >> "$DATA/calls"; return "$MOUNT_RESULT"; }
write_clean_hosts() { : > "$DATA/hosts.clean"; }
write_hosts() { [ "$CLEAN_RESULT" = 0 ] && [ -f "$1" ]; }
flush_dns() { :; }
umount() { [ "$UMOUNT_RESULT" = 0 ] || return 1; : > "$MOUNTS"; }
sh() {
  printf '%s\\n' "$2" >> "$DATA/calls"
  [ "$APK_RESULT" = 0 ] || return 1
  case "$2" in setoff) : > "$ADB_EXT/skip_off" ;; unsetoff) rm -f "$ADB_EXT/skip_off" ;; esac
}
case "$1" in
''' + branches + '\nesac\n'
            env = dict(os.environ, DATA=temp, MODDIR=temp, _SKIP_LEGACY='1',
                       ADB_EXT=str(root / 'ext'), MOUNTS=str(mounts),
                       BUILD_RESULT=str(build), MOUNT_RESULT=str(mount),
                        APK_RESULT=str(apk), UMOUNT_RESULT=str(unmount), CLEAN_RESULT=str(clean),
                        CONTENT_OWNED=str(content_owned))
            result = subprocess.run(['sh', '-c', shell, 'test', action],
                                    env=env, text=True, capture_output=True)
            return result, (root / 'disabled').exists(), (root / 'calls').read_text() if (root / 'calls').exists() else ''

    def test_enable_build_failure_restores_disabled(self):
        result, disabled, calls = self.run_switch('enable', disabled=True, build=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(disabled)
        self.assertNotIn('ok', result.stdout)
        self.assertEqual(calls, '')

    def test_enable_mount_or_apk_failure(self):
        for kwargs in ({'mount': 1}, {'apk': 1}):
            with self.subTest(kwargs=kwargs):
                result, _, _ = self.run_switch('enable', **kwargs)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn('ok', result.stdout)

    def test_enable_during_suspend_does_not_mount_or_resume_apk(self):
        result, disabled, calls = self.run_switch('enable', disabled=True, suspended=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(disabled)
        self.assertIn('apply-deferred', result.stdout)
        self.assertIn('suspended=1', result.stdout)
        self.assertNotIn('mount', calls)
        self.assertNotIn('unsetoff', calls)

    def test_disable_failures_continue_to_apk(self):
        for kwargs in ({'clean': 1}, {'apk': 1}):
            with self.subTest(kwargs=kwargs):
                result, disabled, calls = self.run_switch('disable', **kwargs)
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(disabled)
                self.assertIn('setoff', calls)
                self.assertNotIn('ok', result.stdout)

    def test_disable_content_owned_mount_writes_disabled_marker(self):
        # 用户反馈「点了关闭，过一会又自己打开」：根因是归属未知时先卸载失败就
        # exit 1，disabled 标记根本没写，守护进程误判异常自动重挂。
        # 现在内容一致的挂载视为本模块规则，仍写禁用标记（表达用户意图）。
        result, disabled, calls = self.run_switch('disable', mounted=True, content_owned=1)
        self.assertTrue(disabled)

    def test_disable_foreign_mount_does_not_write_marker(self):
        # 真正的外挂（内容不是本模块规则）保持原样，不写 disabled 标记。
        result, disabled, calls = self.run_switch('disable', mounted=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(disabled)

    def test_success(self):
        for action in ('enable', 'disable'):
            result, disabled, calls = self.run_switch(action, disabled=True, mounted=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(disabled, action == 'disable')
            self.assertEqual(result.stdout.strip(), 'ok')
            self.assertIn('unsetoff' if action == 'enable' else 'setoff', calls)


if __name__ == '__main__':
    unittest.main()
