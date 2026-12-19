import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts/firewall.sh'
MOCK = r'''#!/bin/sh
name=${0##*/}
echo "$name $*" >> "$MOCK_DIR/calls"
case "$name $*" in
  'dumpsys package '*) echo 'userId=10123' ;;
  'pm path '*) echo package:/a.apk ;;
  'pm list packages -s --user 0') [ "${SYSTEM:-0}" = 1 ] && echo package:test.app; exit 0 ;;
  'pm list packages -U --user 0') echo 'package:test.app uid:10123'; [ "${SHARED:-0}" = 1 ] && echo 'package:other.app uid:10123'; exit 0 ;;
  'pm list packages -d --user 0') [ "${BAD_QUERY:-0}" = 1 ] && exit 1; [ -f "$MOCK_DIR/disabled" ] && echo package:test.app; exit 0 ;;
  'pm list packages -e --user 0') [ ! -f "$MOCK_DIR/disabled" ] && echo package:test.app; exit 0 ;;
  'pm disable-user --user 0 test.app') touch "$MOCK_DIR/disabled" ;;
  'pm enable --user 0 test.app') [ "${FAIL_RESTORE:-0}" = 1 ] && exit 1; rm -f "$MOCK_DIR/disabled" ;;
  'cmd appops get test.app') [ "${FAIL_BACKUP:-0}" = 1 ] && exit 1; echo 'READ_PHONE_STATE: allow' ;;
  'iptables -L OUTPUT -n') exit 0 ;;
  'iptables -C '*) exit 1 ;;
  'iptables '*) exit 0 ;;
  *) exit 0 ;;
esac
'''

class FirewallSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        # 保留旧恢复辅助函数的回归；生产入口当前冻结，独立的 freeze 测试负责验证不可达。
        text = SCRIPT.read_text()
        start = text.index('# 现有规则缺少可验证的归属')
        end = text.index('SELF=', start)
        self.legacy_script = self.root / 'firewall-legacy.sh'
        self.legacy_script.write_text(text[:start] + text[end:])
        self.bin = self.root / 'bin'; self.bin.mkdir()
        for name in ('pm', 'cmd', 'dumpsys', 'iptables'):
            p = self.bin / name; p.write_text(MOCK); p.chmod(0o755)
        self.data = self.root / 'data'; self.data.mkdir()
        (self.data / 'firewall.conf').write_text('TARGET_PACKAGES="test.app"\nHARD_DISABLE=1\nRESTRICT_APPOPS=0\nLAN_ALLOW=0\n')
        self.env = dict(os.environ, PATH=str(self.bin) + ':/usr/bin:/bin', ADB_DATA=str(self.data), MOCK_DIR=str(self.root))

    def run_script(self, action, **env):
        return subprocess.run(['sh', str(self.legacy_script), action], env=dict(self.env, **env), text=True, capture_output=True)

    def calls(self):
        return (self.root / 'calls').read_text() if (self.root / 'calls').exists() else ''

    def test_enabled_restored(self):
        # apply may fail rules_present with the mock; the rollback still restores.
        self.run_script('enable')
        self.assertIn('pm disable-user --user 0 test.app', self.calls())
        self.assertIn('pm enable --user 0 test.app', self.calls())
        self.assertFalse((self.root / 'disabled').exists())

    def test_original_disabled_never_enabled(self):
        (self.root / 'disabled').touch()
        self.run_script('enable')
        self.assertNotIn('pm enable --user 0 test.app', self.calls())
        self.assertTrue((self.root / 'disabled').exists())

    def test_backup_failure_no_enabled_flag(self):
        result = self.run_script('enable', FAIL_BACKUP='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.data / 'firewall.enable').exists())
        self.assertNotIn('pm disable-user', self.calls())

    def test_query_failure_no_guess(self):
        self.assertNotEqual(self.run_script('enable', BAD_QUERY='1').returncode, 0)
        self.assertNotIn('pm disable-user', self.calls())

    def test_shared_uid_is_never_changed(self):
        self.assertNotEqual(self.run_script('enable', SHARED='1').returncode, 0)
        self.assertNotIn('pm disable-user', self.calls())
        self.assertNotIn('cmd appops set', self.calls())

    def test_system_app_with_unique_application_uid_can_be_processed(self):
        self.run_script('enable', SYSTEM='1')
        self.assertIn('pm disable-user --user 0 test.app', self.calls())

    def test_restore_failure_retains_marker(self):
        self.run_script('enable', FAIL_RESTORE='1')
        self.assertTrue((self.data / 'firewall_bak/changed.disable.test.app').exists())
        self.assertTrue((self.root / 'disabled').exists())
        self.run_script('clear')
        self.assertFalse((self.root / 'disabled').exists())

    def test_no_marker_no_enable_or_blind_appops_reset(self):
        self.run_script('clear')
        self.assertNotIn('pm enable', self.calls())
        self.assertNotIn('cmd appops set', self.calls())

    def test_legacy_backup_is_preserved_and_not_silently_accepted(self):
        bak = self.data / 'firewall_bak'
        bak.mkdir()
        (bak / '.done').write_text('old\n')
        (bak / 'pkgs.txt').write_text('test.app\n')
        (bak / 'appops.test.app').write_text('READ_PHONE_STATE: allow\n')
        (bak / 'state.test.app').write_text('enabled\n')
        result = self.run_script('clear')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((bak / 'appops.test.app').exists())
        self.assertNotIn('cmd appops set', self.calls())
        self.assertNotEqual(self.run_script('enable').returncode, 0)
        self.assertTrue((bak / 'appops.test.app').exists())

    def test_unmatched_change_markers_preserve_backup(self):
        for marker in ('changed.appop.test.app.FINE_LOCATION', 'changed.disable.missing.app'):
            with self.subTest(marker=marker):
                bak = self.data / 'firewall_bak'
                bak.mkdir(exist_ok=True)
                (bak / '.done').touch()
                (bak / '.tracked-v2').touch()
                (bak / 'pkgs.txt').write_text('test.app\n')
                (bak / 'appops.test.app').write_text('READ_PHONE_STATE: allow\n')
                (bak / 'state.test.app').write_text('enabled\n')
                pending = bak / marker
                pending.touch()
                self.assertNotEqual(self.run_script('clear').returncode, 0)
                self.assertTrue(pending.exists())
                self.assertTrue((bak / 'appops.test.app').exists())
                pending.unlink()

if __name__ == '__main__':
    unittest.main()
