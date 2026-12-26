import os
from pathlib import Path
import subprocess
import tempfile
import unittest

INSTALLER = Path(__file__).resolve().parents[1] / 'customize.sh'

class InstallRebuildSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.data = Path(self.tmp.name)
        text = INSTALLER.read_text()
        self.queue = 'queue_rebuild_pending() {' + text.split('queue_rebuild_pending() {', 1)[1].split('\n}\n', 1)[0] + '\n}\n'
        self.inspect = 'inspect_existing_full_rules() {' + text.split('inspect_existing_full_rules() {', 1)[1].split('\n}\n', 1)[0] + '\n}\n'
        self.copy_full = 'install_copy_full_rules() {' + text.split('install_copy_full_rules() {', 1)[1].split('\n}\n', 1)[0] + '\n}\n'
        self.state = 'install_rules_state() {' + text.split('install_rules_state() {', 1)[1].split('\n}\n', 1)[0] + '\n}\n'

    def call(self, value):
        script = self.queue + '\nqueue_rebuild_pending "$1"\n'
        return subprocess.run(['sh', '-c', script, 'test', value],
                              env=dict(os.environ, DATA_DIR=str(self.data)),
                              text=True, capture_output=True, timeout=5)

    def test_new_request_is_created_exclusively(self):
        self.assertEqual(self.call('131').returncode, 0)
        request = self.data / 'rebuild.pending'
        self.assertEqual(request.read_text(), '131\n')
        self.assertEqual(self.call('132').returncode, 0)
        self.assertEqual(request.read_text(), '131\n')

    def test_existing_unknown_or_link_is_not_overwritten(self):
        request = self.data / 'rebuild.pending'
        request.write_text('user content\n')
        self.assertNotEqual(self.call('131').returncode, 0)
        self.assertEqual(request.read_text(), 'user content\n')
        request.unlink()
        outside = self.data / 'foreign'
        outside.write_text('keep')
        request.symlink_to(outside)
        self.assertNotEqual(self.call('131').returncode, 0)
        self.assertTrue(request.is_symlink())
        self.assertEqual(outside.read_text(), 'keep')

    def test_old_full_rules_are_not_rewritten_in_place(self):
        text = INSTALLER.read_text()
        start = text.index('  if [ "$_cnt" -ge 10 ] && [ "$(head -n1 "$DATA_DIR/hosts.full"')
        end = text.index('\n  fi', start) + len('\n  fi')
        full = self.data / 'hosts.full'
        full.write_text('old rules without header\n')
        other = self.data / 'other-hardlink'
        os.link(full, other)
        result = subprocess.run(['sh', '-c', 'ui_print() { :; }; _cnt=10\n' + text[start:end]],
                                env=dict(os.environ, DATA_DIR=str(self.data)),
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(full.read_text(), 'old rules without header\n')
        self.assertEqual(other.read_text(), 'old rules without header\n')
        self.assertFalse((self.data / 'hosts.full.mk').exists())

    def test_existing_full_rules_distinguishes_zero_from_error_or_symlink(self):
        script = self.inspect + '\ninspect_existing_full_rules\n'
        env = dict(os.environ, DATA_DIR=str(self.data))
        def run():
            return subprocess.run(['sh', '-c', script], env=env, capture_output=True, text=True, timeout=5)
        self.assertEqual(run().stdout.strip(), '0')
        full = self.data / 'hosts.full'
        full.write_text('only localhost\n')
        self.assertEqual(run().stdout.strip(), '0')
        full.unlink()
        outside = self.data / 'outside'
        outside.write_text('foreign\n')
        full.symlink_to(outside)
        self.assertNotEqual(run().returncode, 0)
        self.assertEqual(outside.read_text(), 'foreign\n')
        full.unlink()
        full.write_text('0.0.0.0 sample\n')
        bindir = self.data / 'bin'
        bindir.mkdir()
        grep = bindir / 'grep'
        grep.write_text('#!/bin/sh\nexit 2\n')
        grep.chmod(0o755)
        env['PATH'] = str(bindir) + os.pathsep + env['PATH']
        self.assertNotEqual(run().returncode, 0)

    def test_install_copy_replaces_inode_without_truncating_old_mount(self):
        mod = self.data / 'module'
        etc = mod / 'system/etc'
        etc.mkdir(parents=True)
        full = self.data / 'hosts.full'
        full.write_text('new rules\n')
        target = etc / 'hosts'
        target.write_text('old rules\n')
        old = self.data / 'old-mounted-inode'
        os.link(target, old)
        env = dict(os.environ, DATA_DIR=str(self.data), MODPATH=str(mod))
        script = self.copy_full + '\ninstall_copy_full_rules\n'
        result = subprocess.run(['sh', '-c', script], env=env, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(target.read_text(), 'new rules\n')
        self.assertEqual(old.read_text(), 'old rules\n')
        self.assertEqual(list(etc.glob('.hosts-install.*')), [])

    def test_install_copy_rejects_symlink_or_failed_replace(self):
        mod = self.data / 'module'
        etc = mod / 'system/etc'
        etc.mkdir(parents=True)
        (self.data / 'hosts.full').write_text('new rules\n')
        foreign = self.data / 'foreign'
        foreign.write_text('keep')
        target = etc / 'hosts'
        target.symlink_to(foreign)
        env = dict(os.environ, DATA_DIR=str(self.data), MODPATH=str(mod))
        script = self.copy_full + '\ninstall_copy_full_rules\n'
        self.assertNotEqual(subprocess.run(['sh', '-c', script], env=env, capture_output=True).returncode, 0)
        self.assertEqual(foreign.read_text(), 'keep')
        target.unlink()
        target.write_text('old rules\n')
        bindir = self.data / 'bin'
        bindir.mkdir()
        mv = bindir / 'mv'
        mv.write_text('#!/bin/sh\nexit 1\n')
        mv.chmod(0o755)
        env['PATH'] = str(bindir) + os.pathsep + env['PATH']
        self.assertNotEqual(subprocess.run(['sh', '-c', script], env=env, capture_output=True).returncode, 0)
        self.assertEqual(target.read_text(), 'old rules\n')
        self.assertEqual(list(etc.glob('.hosts-install.*')), [])

    def test_install_logging_preserves_legacy_or_unknown_files(self):
        text = INSTALLER.read_text().split('ilog "=== 开始安装', 1)[0]
        script = 'ui_print() { :; }\n' + text + '\nilog sample\n'
        env = dict(os.environ, ADB_DATA=str(self.data))
        foreign = self.data / 'foreign'
        foreign.write_text('keep')
        old = self.data / 'install.log'
        old.symlink_to(foreign)
        result = subprocess.run(['sh', '-c', script], env=env, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertTrue(old.is_symlink())
        self.assertEqual(foreign.read_text(), 'keep')
        self.assertIn('sample', (self.data / 'install.log.v2').read_text())
        (self.data / 'install.log.v2').write_text('user-owned unknown\n')
        result = subprocess.run(['sh', '-c', script], env=env, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual((self.data / 'install.log.v2').read_text(), 'user-owned unknown\n')

    def test_installer_refuses_symlinked_data_directory(self):
        text = INSTALLER.read_text().split('ilog "=== 开始安装', 1)[0]
        script = 'ui_print() { :; }\n' + text
        outside = self.data / 'outside'
        outside.mkdir()
        (outside / 'keep').write_text('user-owned')
        link = self.data / 'data-link'
        link.symlink_to(outside, target_is_directory=True)
        result = subprocess.run(['sh', '-c', script], env=dict(os.environ, ADB_DATA=str(link)),
                                capture_output=True, timeout=5)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((outside / 'keep').read_text(), 'user-owned')
        self.assertEqual(sorted(p.name for p in outside.iterdir()), ['keep'])

    def test_rules_state_preserves_cached_copy_without_downloads_and_respects_pause(self):
        script = self.inspect + self.state + '\ninstall_rules_state "$1"\n'
        env = dict(os.environ, DATA_DIR=str(self.data))
        def state(has_sources):
            return subprocess.check_output(['sh', '-c', script, 'test', has_sources], env=env, text=True).strip()
        self.assertEqual(state('0'), 'fresh')
        full = self.data / 'hosts.full'
        full.write_text('0.0.0.0 example.test\n')
        self.assertEqual(state('0'), 'preserve 1')
        self.assertEqual(state('1'), 'upgrade 1')
        for flag in ('disabled', 'paused', 'suspended'):
            marker = self.data / flag
            marker.symlink_to(self.data / 'unreadable')
            self.assertEqual(state('1'), 'inactive')
            marker.unlink()
        full.unlink()
        full.symlink_to(self.data / 'unknown')
        self.assertEqual(state('0'), 'unknown')

if __name__ == '__main__':
    unittest.main()


class InstallDirectoryCompatibility(unittest.TestCase):
    def test_writable_group_data_dir_is_installed_not_aborted(self):
        # 旧版本从不因 data 目录 0775/0777 而失败；142 后新增硬校验曾导致 KSU 报安装失败。
        import shutil
        root = Path(__file__).resolve().parents[1]
        for mode in (0o775, 0o777):
            with self.subTest(mode=oct(mode)), tempfile.TemporaryDirectory() as tmp:
                base = Path(tmp)
                module = base / 'module'
                data = base / 'data'
                (module / 'scripts').mkdir(parents=True)
                (module / 'rules').mkdir()
                (module / 'system/etc').mkdir(parents=True)
                shutil.copy(root / 'customize.sh', module / 'customize.sh')
                shutil.copy(root / 'rules/sources.default', module / 'rules/sources.default')
                (module / 'module.prop').write_text('id=test\n')
                (module / 'system/etc/hosts').write_text('127.0.0.1 localhost\n')
                (module / 'scripts/adblock.sh').write_text('#!/bin/sh\nexit 0\n')
                (module / 'scripts/pathlock.sh').write_text('#!/bin/sh\nexit 0\n')
                (module / 'scripts/firewall_managed.sh').write_text('#!/bin/sh\nexit 0\n')
                data.mkdir()
                data.chmod(mode)
                env = dict(os.environ, ADB_DATA=str(data), MODPATH=str(module),
                           KSU='', APATCH='', MAGISK_VER='')
                result = subprocess.run(['sh', '-c', 'ui_print() { :; }; set_perm() { :; }; '
                                         'set_perm_recursive() { :; }; . "$MODPATH/customize.sh"'],
                                        env=env, text=True, capture_output=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stderr)
                # 安装成功并尽量收紧其他用户写权限（原文件内容不动）。
                self.assertEqual(data.stat().st_mode & 0o022, 0)
