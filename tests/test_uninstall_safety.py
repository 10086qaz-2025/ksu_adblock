import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'uninstall.sh'
RESTORE = Path(__file__).resolve().parents[1] / 'scripts' / 'uninstall_restore.sh'


class UninstallSafetyTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.module = root / 'module'
        self.scripts = self.module / 'scripts'
        self.scripts.mkdir(parents=True)
        self.data = root / 'data'
        self.data.mkdir()
        self.bin = root / 'bin'
        self.bin.mkdir()
        self.service_d = root / 'service.d'
        self.service_d.mkdir()
        shutil.copyfile(SOURCE, self.module / 'uninstall.sh')
        shutil.copyfile(RESTORE, self.scripts / 'uninstall_restore.sh')
        for name in ('firewall', 'pathlock', 'observe', 'skipapk', 'guard', 'adblock', 'splash', 'system'):
            self.stub(name, 'echo "%s $*" >> "$ADB_DATA/calls"' % name)
        # Fail closed if uninstall unexpectedly invokes a system-mutating command.
        for name in ('chattr', 'pm', 'iptables', 'ip6tables', 'nft', 'cmd', 'toybox'):
            p = self.bin / name
            p.write_text('#!/bin/sh\necho invoked >> "$ADB_DATA/forbidden"\nexit 1\n')
            p.chmod(0o755)

    def stub(self, name, body):
        (self.scripts / (name + '.sh')).write_text('#!/bin/sh\n' + body + '\n')

    def env(self, **extra):
        env = os.environ.copy()
        env.update(ADB_DATA=str(self.data), ADB_SERVICE_D=str(self.service_d),
                   PATH=str(self.bin) + ':/usr/bin:/bin')
        env.update(extra)
        return env

    def run_uninstall(self):
        return subprocess.run(['sh', str(self.module / 'uninstall.sh')], env=self.env(),
                              text=True, capture_output=True, timeout=15)

    def run_restore(self, **extra):
        script = self.data / 'uninstall-mod' / 'scripts' / 'uninstall_restore.sh'
        return subprocess.run(['sh', str(script)], env=self.env(**extra),
                              text=True, capture_output=True, timeout=15)

    def test_success_copies_scripts_and_registers_after_boot_plan(self):
        (self.data / 'user-data').write_text('important')
        (self.data / 'pathlock_user.txt').write_text('/data/unowned\n')
        (self.data / 'system_applied.txt').write_text('miui:passport_ad_status\n')
        (self.data / 'firewall.managed.state').write_text('on\n')
        self.stub('splash', 'echo unsafe >> "$ADB_DATA/forbidden"')
        self.stub('skipapk', 'echo unsafe >> "$ADB_DATA/forbidden"; exit 1')
        result = self.run_uninstall()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.data / 'user-data').read_text(), 'important')
        self.assertFalse((self.data / 'forbidden').exists())
        plan = (self.data / 'uninstall.plan').read_text().splitlines()
        self.assertEqual(plan, ['system-restore', 'firewall-managed'])
        entry = self.service_d / 'ksu_adblock_uninstall.sh'
        self.assertTrue(entry.is_file())
        self.assertTrue(entry.stat().st_mode & 0o111, 'service.d 入口必须有可执行权限')
        entry_text = entry.read_text()
        self.assertIn('# ksu_adblock-uninstall-restore', entry_text)
        self.assertIn('ADB_UNINSTALL_BOOT_WAIT=1 ADB_UNINSTALL_PURGE=1', entry_text)
        self.assertIn('spawn.sh', entry_text)
        self.assertTrue((self.data / 'uninstall-mod/scripts/uninstall_restore.sh').is_file())
        log = (self.data / 'uninstall.log').read_text()
        self.assertIn('guard stop', (self.data / 'calls').read_text())
        self.assertIn('待开机后恢复', log)

    def test_after_boot_restore_calls_each_planned_item_and_cleans_up(self):
        (self.data / 'system_applied.txt').write_text('miui:passport_ad_status\n')
        (self.data / 'firewall.managed.state').write_text('on\n')
        self.stub('system', 'echo "system $*" >> "$ADB_DATA/calls"')
        self.stub('firewall_managed', 'echo "firewall_managed $*" >> "$ADB_DATA/calls"')
        getprop = self.bin / 'getprop'
        getprop.write_text('#!/bin/sh\nprintf "1\\n"\n')
        getprop.chmod(0o755)
        # 在没有 boot_completed 时恢复引擎不动作，计划保留。
        (self.data / 'booting').write_text('')
        getprop.write_text('#!/bin/sh\nprintf "0\\n"\n')
        self.assertEqual(self.run_uninstall().returncode, 0)
        pre = self.run_restore()
        self.assertEqual(pre.returncode, 0)
        self.assertTrue((self.data / 'uninstall.plan').exists())
        getprop.write_text('#!/bin/sh\nprintf "1\\n"\n')
        result = self.run_restore()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = [c for c in (self.data / 'calls').read_text().splitlines() if ' ' in c and not c.startswith('guard') and not c.startswith('adblock')]
        self.assertEqual(calls, ['system uninstall-restore', 'firewall_managed remove'])
        self.assertFalse((self.data / 'uninstall.plan').exists())
        self.assertFalse((self.data / 'uninstall-mod').exists())
        self.assertFalse((self.service_d / 'ksu_adblock_uninstall.sh').exists())

    def test_failed_after_boot_item_is_retained_and_retried(self):
        (self.data / 'system_applied.txt').write_text('miui:passport_ad_status\n')
        (self.data / 'firewall.managed.state').write_text('on\n')
        self.stub('system', 'echo "system $*" >> "$ADB_DATA/calls"; exit 1')
        self.stub('firewall_managed', 'echo "firewall_managed $*" >> "$ADB_DATA/calls"')
        getprop = self.bin / 'getprop'
        getprop.write_text('#!/bin/sh\nprintf "1\\n"\n')
        getprop.chmod(0o755)
        self.assertEqual(self.run_uninstall().returncode, 0)
        result = self.run_restore()
        self.assertEqual(result.returncode, 0)
        self.assertEqual((self.data / 'uninstall.plan').read_text().splitlines(), ['system-restore'])
        self.assertIn('恢复失败，保留: system-restore', (self.data / 'uninstall.log').read_text())
        (self.data / 'uninstall-mod/scripts/system.sh').write_text(
            '#!/bin/sh\necho "system $*" >> "$ADB_DATA/calls"\n')
        self.assertEqual(self.run_restore().returncode, 0)
        self.assertFalse((self.data / 'uninstall.plan').exists())
        calls = (self.data / 'calls').read_text().splitlines()
        self.assertEqual([c for c in calls if not c.startswith(('guard', 'adblock'))],
                         ['system uninstall-restore', 'firewall_managed remove',
                          'system uninstall-restore'])

    def test_splash_fake_success_with_residual_record_fails(self):
        self.stub('splash', 'echo called >> "$ADB_DATA/splash-called"; exit 0')
        record = self.data / 'splash_locked.list'
        record.write_text('com.example.app cache/item\n')
        result = self.run_uninstall()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(record.read_text(), 'com.example.app cache/item\n')
        self.assertTrue((self.data / 'splash-called').exists())
        self.assertFalse((self.data / 'forbidden').exists())
        self.assertIn('splash', (self.data / 'uninstall.log').read_text())

    def test_pathlock_pending_and_done_are_preserved(self):
        (self.data / 'pathlock.pending').write_text('/data/unknown\n')
        (self.data / 'pathlock_done.txt').write_text('/data/locked\n')
        self.stub('pathlock', 'echo injected-error; exit 1')
        result = self.run_uninstall()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.data / 'pathlock.pending').read_text(), '/data/unknown\n')
        self.assertEqual((self.data / 'pathlock_done.txt').read_text(), '/data/locked\n')
        log = (self.data / 'uninstall.log').read_text()
        self.assertIn('injected-error', log)
        self.assertIn('保留', log)

    def test_valid_rebuild_request_is_not_uninstall_transaction(self):
        pending = self.data / 'rebuild.pending'
        for content in ('missing\n', '131\n'):
            pending.write_text(content)
            result = self.run_uninstall()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(pending.read_text(), content)
            self.assertFalse((self.data / 'uninstall.plan').exists())

    def test_symbolic_log_is_preserved(self):
        foreign = self.data.parent / 'other'
        foreign.write_text('keep')
        (self.data / 'uninstall.log').symlink_to(foreign)
        result = self.run_uninstall()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(foreign.read_text(), 'keep')


    def test_entry_waits_for_boot_then_restores_and_purges_data(self):
        (self.data / 'system_applied.txt').write_text('miui:passport_ad_status\n')
        (self.data / 'firewall.managed.state').write_text('on\n')
        self.stub('system', 'echo "system $*" >> "$ADB_DATA/calls"')
        self.stub('firewall_managed', 'echo "firewall_managed $*" >> "$ADB_DATA/calls"')
        # 入口通过 spawn.sh 后台启动；测试里让 spawn.sh 同步执行其命令。
        (self.scripts / 'spawn.sh').write_text('#!/bin/sh\nshift\nexec "$@"\n')
        counter = self.data.parent / 'getprop.count'
        getprop = self.bin / 'getprop'
        getprop.write_text(
            '#!/bin/sh\n'
            'if [ "$1" = sys.boot_completed ]; then\n'
            '  if [ -f "$COUNTER" ]; then echo 1; else : > "$COUNTER"; echo 0; fi\n'
            '  exit 0\n'
            'fi\nexit 1\n')
        getprop.chmod(0o755)
        self.assertEqual(self.run_uninstall().returncode, 0)
        entry = self.service_d / 'ksu_adblock_uninstall.sh'
        env = self.env(COUNTER=str(counter))
        result = subprocess.run(['sh', str(entry)], env=env, text=True,
                                capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.data / 'uninstall.plan').exists())
        self.assertFalse(entry.exists(), '恢复完成后应删除 service.d 入口')
        self.assertFalse(self.data.exists(), '自动恢复全部完成后应清理模块数据目录')


if __name__ == '__main__':
    unittest.main()
