import os
import pathlib
import subprocess
import tempfile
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
  echo 'com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService'
  if [ "$MOCK_COMPONENT" = disabled ]; then echo 'disabledComponents:'; echo ' com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService'; fi
  if [ "$MOCK_COMPONENT" = enabled ]; then echo 'enabledComponents:'; echo ' com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService'; fi ;;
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
        self.assertEqual(self.run_script('xsof-off').returncode, 0)
        self.assertIn('xsof:default:' + COMP, self.state.read_text())
        (self.root / 'fail-enable').touch()
        self.assertNotEqual(self.run_script('xsof-on').returncode, 0)
        self.assertIn('xsof:default:' + COMP, self.state.read_text())
        (self.root / 'fail-enable').unlink()
        self.assertEqual(self.run_script('xsof-on').returncode, 0)
        self.state.write_text('xsof:' + COMP + '\nanalytics:off\n')
        self.assertNotEqual(self.run_script('xsof-on').returncode, 0)
        self.assertNotEqual(self.run_script('analytics-on').returncode, 0)
        self.assertIn('analytics:off', self.state.read_text())
        self.assertIn('xsof:' + COMP, self.state.read_text())

    def test_xsof_reuses_original_and_refuses_conflicting_records(self):
        self.assertEqual(self.run_script('xsof-off').returncode, 0)
        self.assertEqual(self.run_script('xsof-off', MOCK_COMPONENT='enabled').returncode, 0)
        self.assertEqual(self.state.read_text(), 'xsof:default:' + COMP + '\n')
        self.state.write_text(self.state.read_text() + 'xsof:enabled:' + COMP + '\n')
        self.log.write_text('')
        self.assertNotEqual(self.run_script('xsof-off').returncode, 0)
        self.assertNotEqual(self.run_script('xsof-on').returncode, 0)
        self.assertNotIn('disable ' + COMP, self.log.read_text())
        self.assertNotIn('default-state ' + COMP, self.log.read_text())
        self.assertEqual(len(self.state.read_text().splitlines()), 2)

    def test_reapply_returns_aggregate_status(self):
        self.assertEqual(self.run_script('reapply').returncode, 0)
        self.state.write_text('analytics:enable:0\n')
        self.assertEqual(self.run_script('reapply').returncode, 0)
        (self.root / 'fail-disable').touch()
        self.assertNotEqual(self.run_script('reapply').returncode, 0)
        self.assertIn('analytics:enable:0', self.state.read_text())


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


if __name__ == '__main__':
    unittest.main()
