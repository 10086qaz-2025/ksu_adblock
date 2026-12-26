import os
import pathlib
import subprocess
import tempfile
import time
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts/system.sh'
COMP = 'com.miui.securitycenter/com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService'


class RestoreSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.state = self.root / 'system_applied.txt'
        self.log = self.root / 'calls'
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.environ['PATH'],
                        ADB_DATA=str(self.root), ADB_XSOF_DB=str(self.root / 'absent.db'),
                        MOCK_ROOT=str(self.root))
        self.mock('pm', '''echo "$*" >> "$MOCK_ROOT/calls"
case "$1" in
 path) exit 0 ;;
 disable-user) [ ! -f "$MOCK_ROOT/fail-disable" ] ;;
 suspend) [ ! -f "$MOCK_ROOT/fail-suspend" ] ;;
 unsuspend) [ ! -f "$MOCK_ROOT/fail-unsuspend" ] ;;
 disable) echo 'new state: disabled' ;;
 enable|default-state) [ ! -f "$MOCK_ROOT/fail-enable" ] ;;
esac''')
        self.mock('dumpsys', '''case "$2" in
 com.miui.analytics) echo "User 0: enabled=${MOCK_ENABLED:-0} suspended=${MOCK_SUSPENDED:-false}" ;;
 com.miui.securitycenter)
  echo 'Resolver:'; echo ' com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService'
  echo 'Packages:'; echo '  Package [com.miui.securitycenter] (abc):'; echo '    User 0: installed=true enabled=0'
  if [ "$MOCK_COMPONENT" = disabled ]; then echo '      disabledComponents:'; echo '        com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService'; fi
  if [ "$MOCK_COMPONENT" = enabled ]; then echo '      enabledComponents:'; echo '        com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService'; fi
  echo 'Queries:' ;;
esac''')
        self.mock('settings', 'exit 0')
        self.mock('getprop', 'exit 0')

    def mock(self, name, body):
        path = self.bin / name
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def run_script(self, arg, **env):
        return subprocess.run(['sh', str(SCRIPT), arg], env=dict(self.env, **env),
                              text=True, capture_output=True)

    def test_partial_analytics_and_failed_restore(self):
        (self.root / 'fail-suspend').touch()
        result = self.run_script('analytics-off')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text().splitlines(), ['analytics:enable:0', 'analytics:suspend'])
        (self.root / 'fail-enable').touch()
        result = self.run_script('analytics-on')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('analytics:enable:0', self.state.read_text())
        (self.root / 'fail-enable').unlink()
        self.assertEqual(self.run_script('analytics-on').returncode, 0)
        self.assertEqual(self.state.read_text(), '')

    def test_pre_disabled_and_suspended_are_untouched(self):
        result = self.run_script('analytics-off', MOCK_ENABLED='3', MOCK_SUSPENDED='true')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), '')
        self.assertNotIn('disable-user', self.log.read_text())
        self.assertNotIn('\nsuspend ', self.log.read_text())
        self.assertEqual(self.run_script('xsof-off', MOCK_COMPONENT='disabled').returncode, 0)
        self.assertNotIn('disable ' + COMP, self.log.read_text())

    def test_analytics_reuses_original_state_and_rejects_conflict(self):
        self.state.write_text('analytics:enable:0\n')
        result = self.run_script('analytics-off', MOCK_ENABLED='1')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn('analytics:enable:1', self.state.read_text())
        self.state.write_text('analytics:enable:0\nanalytics:enable:1\n')
        before = self.log.read_text()
        result = self.run_script('analytics-off', MOCK_ENABLED='1')
        self.assertNotEqual(result.returncode, 0)
        later = self.log.read_text()[len(before):]
        self.assertNotIn('disable-user', later)
        self.assertNotIn('suspend ', later)

    def test_xsof_failure_keeps_record_and_legacy_is_unknown(self):
        self.assertEqual(self.run_script('xsof-off', MOCK_COMPONENT='enabled').returncode, 0)
        self.assertIn('xsof:enabled:' + COMP, self.state.read_text())
        (self.root / 'fail-enable').touch()
        self.assertNotEqual(self.run_script('xsof-on').returncode, 0)
        self.assertIn('xsof:enabled:' + COMP, self.state.read_text())
        (self.root / 'fail-enable').unlink()
        self.assertEqual(self.run_script('xsof-on').returncode, 0)
        self.state.write_text('xsof:' + COMP + '\nanalytics:off\n')
        self.assertNotEqual(self.run_script('xsof-on').returncode, 0)
        self.assertNotEqual(self.run_script('analytics-on').returncode, 0)
        self.assertIn('analytics:off', self.state.read_text())
        self.assertIn('xsof:' + COMP, self.state.read_text())

    def test_xsof_reuses_original_and_refuses_conflicting_records(self):
        self.assertEqual(self.run_script('xsof-off', MOCK_COMPONENT='enabled').returncode, 0)
        self.log.write_text('')
        self.assertNotEqual(self.run_script('xsof-off', MOCK_COMPONENT='enabled').returncode, 0)
        self.assertNotIn('disable ' + COMP, self.log.read_text())
        self.assertEqual(self.state.read_text(), 'xsof:enabled:' + COMP + '\n')
        self.state.write_text(self.state.read_text() + 'xsof:default:' + COMP + '\n')
        self.log.write_text('')
        self.assertNotEqual(self.run_script('xsof-off').returncode, 0)
        self.assertNotEqual(self.run_script('xsof-on').returncode, 0)
        self.assertNotIn('disable ' + COMP, self.log.read_text())
        self.assertNotIn('default-state ' + COMP, self.log.read_text())
        self.assertEqual(len(self.state.read_text().splitlines()), 2)

    def test_legacy_disabled_components_are_not_changed_or_purged(self):
        self.state.write_text('xsof:' + COMP + '\n')
        db = self.root / 'absent.db'
        db.write_text('keep')
        result = self.run_script('xsof-off', MOCK_COMPONENT='disabled')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('legacy_unknown=1', result.stdout)
        self.assertIn('skip_purge=1', result.stdout)
        self.assertEqual(db.read_text(), 'keep')
        self.assertEqual(self.state.read_text(), 'xsof:' + COMP + '\n')
        self.assertNotIn('disable ' + COMP, self.log.read_text())

    def test_legacy_enabled_components_remain_blocked(self):
        self.state.write_text('xsof:' + COMP + '\n')
        db = self.root / 'absent.db'
        db.write_text('keep')
        result = self.run_script('xsof-off', MOCK_COMPONENT='enabled')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(db.read_text(), 'keep')
        self.assertEqual(self.state.read_text(), 'xsof:' + COMP + '\n')
        self.assertNotIn('disable ' + COMP, self.log.read_text())

    def test_missing_or_unrecognized_records_never_allow_purge(self):
        db = self.root / 'absent.db'
        other = 'com.miui.securitycenter/com.xiaomi.security.xsof.XSOFProvider'
        for record, expected_code in [('xsof:' + other, 1), ('xsof:unrecognized-private', 1),
                                      ('xsof:default:' + other, 1)]:
            with self.subTest(record=record):
                self.state.write_text(record + '\n')
                db.write_text('keep')
                result = self.run_script('xsof-off', MOCK_COMPONENT='disabled')
                self.assertEqual(result.returncode == 0, expected_code == 0, result.stdout)
                self.assertEqual(db.read_text(), 'keep')
                self.assertEqual(self.state.read_text(), record + '\n')
                if expected_code == 0:
                    self.assertIn('skip_purge=1', result.stdout)

    def test_five_legacy_records_and_android_annotations_are_preserved(self):
        classes = [
            'com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService',
            'com.xiaomi.security.xsof.MiSafetyDetectService',
            'com.xiaomi.security.xsof.frauddetection.provider.FraudDetectionProvider',
            'com.xiaomi.security.xsof.XSOFProvider',
            'com.miui.antifraud.AntiFraudReceiver',
        ]
        self.state.write_text(''.join('xsof:com.miui.securitycenter/' + c + '\n' for c in classes))
        original = self.state.read_text()
        db = self.root / 'absent.db'
        db.write_text('keep')
        dump = ('Packages:\n  Package [com.miui.securitycenter] (abc):\n'
                '    User 0: installed=true enabled=0\n      disabledComponents:\n'
                + ''.join('        ' + c + ' (lastDisabledCaller=shell)\n' for c in classes)
                + 'Queries:\n  User 0: unrelated\n  User 0: unrelated\n')
        self.mock('dumpsys', "cat <<'EOF'\n" + dump + 'EOF')
        result = self.run_script('xsof-off')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('legacy_unknown=5', result.stdout)
        self.assertIn('skip_purge=1', result.stdout)
        self.assertEqual(self.state.read_text(), original)
        self.assertEqual(db.read_text(), 'keep')
        self.assertNotIn('\ndisable ', '\n' + self.log.read_text())

    def test_ambiguous_component_state_never_writes_or_purges(self):
        self.state.write_text('')
        db = self.root / 'absent.db'
        db.write_text('keep')
        self.mock('dumpsys', """cat <<'EOF'
Packages:
  Package [com.miui.securitycenter] (abc):
    User 0: installed=true enabled=0
      disabledComponents:
        com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService
    User 0: installed=true enabled=0
Queries:
EOF""")
        result = self.run_script('xsof-off')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), '')
        self.assertEqual(db.read_text(), 'keep')
        self.assertNotIn('\ndisable ', '\n' + self.log.read_text())

    def test_later_unknown_component_stops_all_changes_before_first_disable(self):
        self.state.write_text('')
        db = self.root / 'absent.db'
        db.write_text('keep')
        self.mock('dumpsys', """cat <<'EOF'
Packages:
  Package [com.miui.securitycenter] (abc):
    User 0: installed=true enabled=0
      enabledComponents:
        com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService
      disabledComponents:
        com.xiaomi.security.xsof.MiSafetyDetectService (unexpected-private-data)
Queries:
EOF""")
        result = self.run_script('xsof-off')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), '')
        self.assertEqual(db.read_text(), 'keep')
        self.assertNotIn('\ndisable ', '\n' + self.log.read_text())

    def test_default_override_is_not_guessed(self):
        self.state.write_text('')
        db = self.root / 'absent.db'
        db.write_text('keep')
        result = self.run_script('xsof-off')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), '')
        self.assertEqual(db.read_text(), 'keep')
        self.assertNotIn('\ndisable ', '\n' + self.log.read_text())

    def test_malformed_user_block_indentation_never_disables(self):
        self.state.write_text('')
        db = self.root / 'absent.db'
        db.write_text('keep')
        self.mock('dumpsys', """cat <<'EOF'
Packages:
  Package [com.miui.securitycenter] (abc):
    User 0: installed=true enabled=0
    disabledComponents:
      com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService
Queries:
EOF""")
        result = self.run_script('xsof-off')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), '')
        self.assertEqual(db.read_text(), 'keep')
        self.assertNotIn('\ndisable ', '\n' + self.log.read_text())

    def test_reapply_returns_aggregate_status(self):
        self.assertEqual(self.run_script('reapply').returncode, 0)
        self.state.write_text('analytics:enable:0\n')
        self.assertEqual(self.run_script('reapply').returncode, 0)
        (self.root / 'fail-disable').touch()
        self.assertNotEqual(self.run_script('reapply').returncode, 0)
        self.assertIn('analytics:enable:0', self.state.read_text())

    def test_read_only_status_does_not_create_state(self):
        self.assertFalse(self.state.exists())
        self.run_script('status')
        self.assertFalse(self.state.exists())

    def test_existing_unknown_lock_fails_closed(self):
        boot = pathlib.Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        lock = self.root / ('.system-lock-' + boot)
        lock.mkdir()
        (lock / 'unknown').write_text('preserve')
        self.mock('sleep', 'exit 0')
        self.state.write_text('analytics:enable:0\n')
        result = self.run_script('analytics-on')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('锁', result.stdout)
        self.assertEqual((lock / 'unknown').read_text(), 'preserve')
        self.assertEqual(self.state.read_text(), 'analytics:enable:0\n')
        self.assertFalse(self.log.exists())

    def test_state_symlink_is_rejected(self):
        target = self.root / 'outside'
        target.write_text('preserve')
        self.state.symlink_to(target)
        result = self.run_script('analytics-on')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(target.read_text(), 'preserve')
        self.assertTrue(self.state.is_symlink())
        self.assertFalse(self.log.exists())

    def test_hardlinked_state_is_rejected_without_modifying_either_name(self):
        target = self.root / 'outside'
        target.write_text('analytics:enable:0\n')
        os.link(target, self.state)
        result = self.run_script('analytics-on')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(target.read_text(), 'analytics:enable:0\n')
        self.assertEqual(self.state.read_text(), 'analytics:enable:0\n')
        self.assertFalse(self.log.exists())

    def test_group_or_world_writable_state_is_rejected(self):
        self.state.write_text('analytics:enable:0\n')
        for mode in (0o664, 0o666):
            with self.subTest(mode=oct(mode)):
                self.state.chmod(mode)
                result = self.run_script('analytics-on')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.state.read_text(), 'analytics:enable:0\n')
                self.assertFalse(self.log.exists())

    def test_untrusted_state_directory_is_rejected(self):
        self.state.write_text('preserve\n')
        self.root.chmod(0o777)
        self.addCleanup(self.root.chmod, 0o700)
        result = self.run_script('analytics-on')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), 'preserve\n')
        self.assertFalse(self.log.exists())

    def test_atomic_record_failure_does_not_mutate_component(self):
        self.state.write_text('other-record\n')
        self.mock('mv', 'exit 1')
        result = self.run_script('analytics-off')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), 'other-record\n')
        self.assertFalse(self.log.exists())

    def test_unsupported_atomic_move_blocks_restore_before_pm(self):
        self.state.write_text('analytics:enable:0\n')
        self.mock('mv', 'exit 1')
        result = self.run_script('analytics-on')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), 'analytics:enable:0\n')
        self.assertFalse(self.log.exists())

    def test_incomplete_or_binary_ledger_is_preserved_before_pm(self):
        for content in (b'analytics:enable:0', b'analytics:enable:0\x00', b'analytics:enable:\x000\n'):
            with self.subTest(content=content):
                self.state.write_bytes(content)
                result = self.run_script('analytics-on')
                self.assertNotEqual(result.returncode, 0)
                self.assertRegex(result.stdout, r'末尾不完整|无效字节')
                self.assertEqual(self.state.read_bytes(), content)
                self.assertFalse(self.log.exists())

    def test_move_ignoring_no_directory_flag_blocks_restore(self):
        self.state.write_text('analytics:enable:0\n')
        self.mock('mv', 'shift; exec /bin/mv "$@"')
        result = self.run_script('analytics-on')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), 'analytics:enable:0\n')
        self.assertFalse(self.log.exists())

    def test_mutators_serialize_across_entrypoints(self):
        self.mock('pm', '''echo "$*" >> "$MOCK_ROOT/calls"
case "$1" in
 path) exit 0 ;;
 disable-user)
   : > "$MOCK_ROOT/entered"
   while [ ! -f "$MOCK_ROOT/release" ]; do sleep 0.05; done ;;
esac
exit 0''')
        first = subprocess.Popen(['sh', str(SCRIPT), 'analytics-off'], env=self.env,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        second = None
        try:
            deadline = time.monotonic() + 5
            while not (self.root / 'entered').exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue((self.root / 'entered').exists())
            second = subprocess.Popen(['sh', str(SCRIPT), 'analytics-on'], env=self.env,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            time.sleep(0.2)
            self.assertNotIn('unsuspend', self.log.read_text())
            self.assertIsNone(second.poll())
            (self.root / 'release').touch()
            output, error = first.communicate(timeout=5)
            self.assertEqual(first.returncode, 0, output + error)
            output, error = second.communicate(timeout=5)
            self.assertEqual(second.returncode, 0, output + error)
            self.assertIn('unsuspend', self.log.read_text())
            self.assertEqual(self.state.read_text(), '')
        finally:
            (self.root / 'release').touch()
            if first.poll() is None:
                first.kill()
                first.communicate()
            if second is not None and second.poll() is None:
                second.kill()
                second.communicate()

    def test_killed_writer_leaves_lock_and_next_writer_fails_closed(self):
        self.state.write_text('analytics:enable:0\n')
        self.mock('pm', '''case "$1" in
 path) exit 0 ;;
 disable-user) : > "$MOCK_ROOT/entered"; exec sleep 2 ;;
esac''')
        first = subprocess.Popen(['sh', str(SCRIPT), 'analytics-off'], env=self.env,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            deadline = time.monotonic() + 5
            while not (self.root / 'entered').exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue((self.root / 'entered').exists())
            first.kill()
            first.communicate(timeout=5)
            self.mock('sleep', 'exit 0')
            result = self.run_script('analytics-on')
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.state.read_text(), 'analytics:enable:0\n')
        finally:
            if first.poll() is None:
                first.kill()
                first.communicate()


class MiuiRestoreSafety(unittest.TestCase):
    mock = RestoreSafety.mock
    run_script = RestoreSafety.run_script

    def setUp(self):
        RestoreSafety.setUp(self)
        self.mock('getprop', 'echo MIUI')
        self.mock('settings', '''echo "settings $*" >> "$MOCK_ROOT/calls"
case "$1" in
 list) [ ! -f "$MOCK_ROOT/fail-list" ] || exit 1; cat "$MOCK_ROOT/settings" ;;
 put|delete) [ "$2:$3" != "global:$MOCK_FAIL_KEY" ] ;;
esac''')
        self.mock('dumpsys', '''echo 'Activity com.android.thememanager.ad.view.activity.AdWebViewActivity'
echo 'User 0: enabled=0'
case "$MOCK_THEME" in
 enabled) echo '  enabledComponents:'; echo '    com.android.thememanager.ad.view.activity.AdWebViewActivity' ;;
 disabled) echo '  disabledComponents:'; echo '    com.android.thememanager.ad.view.activity.AdWebViewActivity' ;;
esac''')
        (self.root / 'settings').write_text('')

    def test_miui_restore_absent_off_false_and_component_states(self):
        for value, component in [('', 'default'), ('passport_ad_status=OFF\ncom.android.thememanager.preferences.using_theme_show_ad=false\n', 'disabled'), ('passport_ad_status=ON\n', 'enabled')]:
            with self.subTest(component=component):
                (self.root / 'settings').write_text(value)
                self.state.write_text('')
                self.log.write_text('')
                self.assertEqual(self.run_script('miui-off', MOCK_THEME=component).returncode, 0)
                self.assertEqual(self.run_script('miui-on').returncode, 0)
                self.assertEqual(self.state.read_text(), '')
                calls = self.log.read_text()
                self.assertIn({'default': 'default-state ', 'disabled': 'disable ', 'enabled': 'enable '}[component] + 'com.android.thememanager/', calls)
                self.assertIn('settings ' + ('put global passport_ad_status OFF' if 'OFF' in value else 'put global passport_ad_status ON' if 'ON' in value else 'delete global passport_ad_status'), calls)

    def test_partial_failure_and_legacy(self):
        self.assertEqual(self.run_script('miui-off').returncode, 0)
        result = self.run_script('miui-on', MOCK_FAIL_KEY='passport_ad_status')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.state.read_text(), 'miui:passport_ad_status:absent\n')
        self.assertEqual(self.run_script('miui-on').returncode, 0)
        self.state.write_text('miui:passport_ad_status\npm:com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity\n')
        self.log.write_text('')
        self.assertNotEqual(self.run_script('miui-on').returncode, 0)
        self.assertEqual(self.log.read_text(), '')
        self.assertIn('原状态未知', self.run_script('miui-off').stdout)

    def test_unreadable_original_fails_closed(self):
        (self.root / 'fail-list').touch()
        self.mock('dumpsys', 'exit 1')
        self.assertNotEqual(self.run_script('miui-off').returncode, 0)
        self.assertNotIn('settings put', self.log.read_text())
        self.assertEqual(self.state.read_text(), '')

    def test_reapply_does_not_create_unrecorded_changes(self):
        self.state.write_text('miui:passport_ad_status:ON\n')
        self.log.write_text('')
        self.run_script('reapply')
        calls = self.log.read_text()
        self.assertIn('settings put global passport_ad_status OFF', calls)
        self.assertNotIn('using_theme_show_ad', calls)
        self.assertNotIn('disable com.android.thememanager/', calls)
        self.assertEqual(self.state.read_text(), 'miui:passport_ad_status:ON\n')

    def test_forget_legacy_backs_up_and_keeps_known_original_records(self):
        original = (
            'miui:passport_ad_status\n'                       # legacy, original unknown
            'miui:theme_show_ad:ON\n'                         # new format, keep
            'xsof:' + COMP + '\n'                             # legacy
            'xsof:enabled:' + COMP + '\n'                     # new format, keep
            'analytics:off\n'                                 # legacy
            'analytics:enable:0\n'
            'analytics:suspend\n'
            'pm:com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity\n')
        self.state.write_text(original)
        result = self.run_script('forget-legacy')
        self.assertEqual(result.returncode, 0, result.stderr)
        backup_line = next(l for l in result.stdout.splitlines() if l.startswith('legacy_backup='))
        backup = pathlib.Path(backup_line.split('=', 1)[1])
        self.assertEqual(backup.read_text(), original)
        # 只移除旧格式行；新格式原值记录与 Analytics 原值保留。
        self.assertIn('miui:theme_show_ad:ON', self.state.read_text())
        self.assertIn('xsof:enabled:' + COMP, self.state.read_text())
        self.assertIn('analytics:enable:0', self.state.read_text())
        self.assertIn('analytics:suspend', self.state.read_text())
        self.assertNotIn('miui:passport_ad_status\n', self.state.read_text())
        self.assertNotIn('xsof:' + COMP + '\n', self.state.read_text())
        self.assertNotIn('analytics:off', self.state.read_text())
        self.assertNotIn('pm:com.android.thememanager/', self.state.read_text())

    def test_forget_legacy_does_not_touch_system_settings(self):
        self.state.write_text('miui:passport_ad_status\n')
        self.log.write_text('')
        result = self.run_script('forget-legacy')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.log.read_text(), '')


if __name__ == '__main__':
    unittest.main()


class UninstallRestore(RestoreSafety):
    """卸载恢复：有原值的精确还原；旧记录（无原值）按已知默认并标注。"""

    def test_legacy_records_restore_defaults_and_clear(self):
        self.state.write_text('miui:passport_ad_status\nmiui:theme_show_ad\nanalytics:off\nxsof:' + COMP + '\n')
        self.mock('getprop', 'printf "HyperOS\n"')
        result = self.run_script('uninstall-restore')
        self.assertEqual(result.returncode, 0, result.stdout)
        out = result.stdout
        self.assertIn('legacy_restored=passport_ad_status', out)
        self.assertIn('legacy_restored=theme_show_ad', out)
        self.assertIn('原值未知', out)
        self.assertEqual(self.state.read_text(), '')

    def test_original_values_are_restored(self):
        self.state.write_text('xsof:default:' + COMP + '\nanalytics:enable:0\n')
        result = self.run_script('uninstall-restore')
        self.assertEqual(result.returncode, 0, result.stdout)
        calls = self.log.read_text()
        self.assertIn('default-state ' + COMP, calls)
        self.assertIn('default-state --user 0 com.miui.analytics', calls)
        self.assertEqual(self.state.read_text(), '')
