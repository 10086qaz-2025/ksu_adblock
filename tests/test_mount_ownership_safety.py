import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'
SHIPPING = '# ksu_adblock\n127.0.0.1 localhost\n::1 localhost ip6-localhost\n'
FULL = '# ksu_adblock\n0.0.0.0 ads.example.test\n'
FOREIGN = 'foreign rules\n'


class MountOwnershipSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        (self.data / 'lists').mkdir()
        (self.data / 'local').mkdir()
        self.module = self.root / 'module'
        self.hosts = self.module / 'system/etc/hosts'
        self.hosts.parent.mkdir(parents=True)
        self.hosts.write_text(FULL)
        self.live = self.root / 'system/etc/hosts'
        self.live.parent.mkdir(parents=True)
        self.live.write_text(FOREIGN)
        self.info = self.root / 'mountinfo'
        self.root_record = '1 1 0:1 / / rw - ext4 /dev/root rw\n'
        self.info.write_text(self.root_record)
        source = SOURCE.read_text()
        start = source.index('write_hosts() {')
        end = source.index('\n}\n\n# 重建锁', start) + 3
        self.functions = self.rewrite(source[start:end])
        self.script = self.module / 'scripts/adblock.sh'
        self.script.parent.mkdir()
        self.script.write_text(self.rewrite(source))
        self.env = dict(os.environ, DATA=str(self.data), HOSTS=str(self.hosts), AWK='awk',
                        MODDIR=str(self.module),
                        ADB_DATA=str(self.data), ADB_HOSTS=str(self.hosts),
                        LIVE=str(self.live), INFO=str(self.info),
                        ADB_STATE_LOCK_HELD='0', ADB_NO_MOUNT='0')
        self.bind = f'mount -o bind {self.hosts} {self.live}\n'
        self.bind_record = f'2 1 0:1 {self.hosts} {self.live} rw - ext4 /dev/root rw\n'
        self.env['BIND_RECORD'] = self.bind_record
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.env['PATH'] = str(self.bin) + ':' + self.env['PATH']
        for executable, body in {
            'mount': r'''
printf 'mount %s %s %s %s\n' "$@" >> "$DATA/calls"
[ "$#" = 4 ] && [ "$1" = -o ] && [ "$2" = bind ] &&
    [ "$3" = "$HOSTS" ] && [ "$4" = "$LIVE" ] || exit 90
[ "$1" = -t ] && [ "$2" = overlay ] && exit 98
[ "${MOUNT_RESULT:-0}" = 0 ] || exit 1
[ "${NO_LIVE_READBACK:-0}" = 1 ] || cp "$3" "$4" || exit 1
[ "${NO_MOUNTINFO_READBACK:-0}" = 1 ] || printf '%s' "$BIND_RECORD" >> "$INFO"
''',
            'umount': 'echo umount >> "$DATA/calls"; exit 89',
            'getprop': 'echo 0',
            'ndc': 'echo ndc >> "$DATA/dns-calls"',
            'cmd': 'echo cmd >> "$DATA/dns-calls"',
            'chcon': ':',
        }.items():
            path = self.bin / executable
            path.write_text('#!/bin/sh\n' + body + '\n')
            path.chmod(0o755)

    def rewrite(self, source):
        # Keep module-relative paths intact; redirect only the live system paths.
        source = re.sub(r'(?<![\w/}])/system(?=/etc(?:/hosts)?\b|["\s])',
                        str(self.live.parent.parent), source)
        return source.replace('/proc/self/mountinfo', str(self.info)).replace(
            '/data/adb', str(self.root / 'fake-adb'))

    def foreign_mount(self, target):
        self.info.write_text(self.root_record + f'2 1 0:2 / {target} rw - overlay foreign rw\n')

    def run_function(self, name='mount_now', **env):
        program = '''
state_lock() { :; }
build_lock() { BUILD_LOCKED=1; }
build_unlock() { BUILD_LOCKED=0; }
''' + self.functions + '\n' + name + '\n'
        return subprocess.run(['sh', '-c', program], env=dict(self.env, **env),
                              text=True, capture_output=True, timeout=5)

    def run_action(self, action, **env):
        return subprocess.run(['sh', str(self.script), action], env=dict(self.env, **env),
                              capture_output=True, text=True, timeout=5)

    def calls(self):
        path = self.data / 'calls'
        return path.read_text() if path.exists() else ''

    def test_unknown_file_and_directory_mounts_are_not_touched(self):
        for target in (self.live, self.live.parent, self.live.parent.parent):
            with self.subTest(target=target):
                self.foreign_mount(target)
                before = self.info.read_bytes()
                result = self.run_function()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('归属未知', result.stderr)
                self.assertEqual(self.info.read_bytes(), before)
                self.assertEqual(self.live.read_text(), FOREIGN)
                self.assertEqual(self.calls(), '')
                self.assertFalse((self.data / 'dns-calls').exists())

    def test_no_mount_permits_bind(self):
        result = self.run_function()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('hosts-visible-matches=1', result.stdout)
        self.assertEqual(self.calls(), self.bind)
        self.assertEqual(self.live.read_text(), FULL)
        self.assertEqual(self.info.read_text(), self.root_record + self.bind_record)

    def test_successful_bind_syscall_requires_mountinfo_and_live_readback(self):
        for absent in ('NO_LIVE_READBACK', 'NO_MOUNTINFO_READBACK'):
            with self.subTest(absent=absent):
                self.info.write_text(self.root_record)
                self.live.write_text(FOREIGN)
                (self.data / 'calls').unlink(missing_ok=True)
                result = self.run_function(**{absent: '1'})
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn('hosts-visible-matches=1', result.stdout)
                self.assertEqual(self.calls(), self.bind)
                self.assertFalse((self.data / 'dns-calls').exists())

    def test_identical_visible_exact_mount_requires_no_replacement(self):
        self.live.write_text(self.hosts.read_text())
        self.info.write_text(self.root_record + f'2 1 0:2 / {self.live} rw - overlay foreign rw\n')
        result = self.run_function()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('hosts-visible-matches=1', result.stdout)
        self.assertEqual(self.calls(), '')
        self.assertEqual(self.live.read_text(), FULL)

    def test_identical_content_with_unreadable_mountinfo_is_unknown(self):
        self.live.write_text(self.hosts.read_text())
        self.info.write_text(self.root_record + 'invalid\n')
        result = self.run_function()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), '')

    def test_visible_old_hosts_matching_module_does_not_hide_different_full_rules(self):
        old = '# ksu_adblock\n' + ''.join('0.0.0.0 old%d.example\n' % i for i in range(12))
        new = '# ksu_adblock\n' + ''.join('0.0.0.0 new%d.example\n' % i for i in range(12))
        self.hosts.write_text(old)
        self.live.write_text(old)
        (self.data / 'hosts.full').write_text(new)
        self.info.write_text(self.root_record + f'2 1 0:2 / {self.live} rw - overlay foreign rw\n')
        result = self.run_function()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('归属未知', result.stderr)
        self.assertNotIn('hosts-visible-matches=1', result.stdout)
        self.assertEqual(self.calls(), '')
        self.assertEqual(self.hosts.read_text(), old)
        self.assertEqual(self.live.read_text(), old)

    def test_legacy_group_writable_full_mounts_when_revision_is_legacy(self):
        full = self.data / 'hosts.full'
        full.write_text(FULL)
        full.chmod(0o664)
        (self.data / 'build.rev').write_text('131\n')
        result = self.run_function()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), self.bind)

    def test_only_validated_full_is_published_and_bind_uses_module_path(self):
        full = self.data / 'hosts.full'
        full.write_text('0.0.0.0 unvalidated.example\n')
        self.hosts.write_text(SHIPPING)
        self.assertNotEqual(self.run_function().returncode, 0)
        self.assertEqual(self.calls(), '')
        self.assertEqual(self.hosts.read_text(), SHIPPING)
        self.assertEqual(self.live.read_text(), FOREIGN)
        full.write_text(FULL)
        full.chmod(0o666)
        self.assertNotEqual(self.run_function().returncode, 0)
        self.assertEqual(self.calls(), '')
        self.assertEqual(self.hosts.read_text(), SHIPPING)
        full.chmod(0o644)
        result = self.run_function()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), self.bind)
        self.assertEqual(self.hosts.read_text(), FULL)
        self.assertEqual(self.live.read_text(), FULL)
        self.assertEqual(full.read_text(), FULL)

    def test_paused_state_cannot_treat_matching_blocking_hosts_as_clean(self):
        (self.data / 'paused').touch()
        (self.data / 'hosts.clean').write_text(SHIPPING.split('\n', 1)[1])
        self.live.write_text(self.hosts.read_text())
        self.info.write_text(self.root_record + f'2 1 0:2 / {self.live} rw - overlay foreign rw\n')
        result = self.run_function()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('归属未知', result.stderr)
        self.assertNotIn('hosts-visible-matches=1', result.stdout)
        self.assertEqual(self.calls(), '')

    def test_resume_uses_full_copy_while_pause_marker_is_still_present(self):
        (self.data / 'paused').touch()
        (self.data / 'hosts.clean').write_text(SHIPPING.split('\n', 1)[1])
        (self.data / 'hosts.full').write_text(self.hosts.read_text())
        self.hosts.write_text(SHIPPING)
        result = self.run_function('mount_now resume-full')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), self.bind)
        self.assertEqual(self.live.read_text(), FULL)
        self.assertTrue((self.data / 'paused').is_file())

    def test_bind_failure_does_not_fall_back_to_overlay(self):
        self.env['MOUNT_RESULT'] = '1'
        result = self.run_function()
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.calls().startswith(self.bind))
        self.assertIn('mount -t overlay', self.calls())
        self.assertEqual(self.info.read_text(), self.root_record)
        self.assertEqual(self.live.read_text(), FOREIGN)
        # Compatibility fallback stages an upper file before trying overlay;
        # since the harness has no kernel overlay, it must not claim success.
        self.assertNotIn('hosts-overlay-fallback=1', result.stdout)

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

    def test_unknown_enable_and_pause_flags_never_mount(self):
        for name in ('disabled', 'paused'):
            with self.subTest(name=name):
                marker = self.data / name
                marker.symlink_to(self.data / 'untrusted')
                result = self.run_function()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.calls(), '')
                self.assertTrue(marker.is_symlink())
                marker.unlink()

    def test_symlink_mount_sources_are_never_used(self):
        outside = self.root / 'outside'
        outside.write_text('foreign\n')
        self.hosts.unlink()
        self.hosts.symlink_to(outside)
        result = self.run_function()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), '')
        self.assertEqual(outside.read_text(), 'foreign\n')
        self.hosts.unlink()
        self.hosts.write_text(FULL)
        (self.data / 'hosts.full').symlink_to(outside)
        result = self.run_function()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), '')
        self.assertEqual(outside.read_text(), 'foreign\n')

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

    def test_stage_reboot_rules_never_changes_mount_and_refuses_inactive_state(self):
        self.hosts.write_text('old module data\n')
        old_inode = self.root / 'old-inode'
        os.link(self.hosts, old_inode)
        full = self.data / 'hosts.full'
        full.write_text(FULL)
        flag = self.data / 'disabled'
        flag.touch()
        result = self.run_action('stage-hosts')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('stage-blocked', result.stdout)
        self.assertEqual(self.hosts.read_text(), 'old module data\n')
        flag.unlink()
        before = sorted(f.name for f in self.data.iterdir())
        for action, marker in (('stage-hosts', 'hosts-staged-for-reboot=1'),
                               ('boot-hosts', 'hosts-boot-prepared=1')):
            with self.subTest(action=action):
                self.hosts.unlink()
                os.link(old_inode, self.hosts)
                result = self.run_action(action)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), marker)
                self.assertEqual(self.hosts.read_bytes(), full.read_bytes())
                self.assertEqual(old_inode.read_text(), 'old module data\n')
                self.assertEqual(self.live.read_text(), FOREIGN)
                self.assertEqual(self.info.read_text(), self.root_record)
                self.assertEqual(self.calls(), '')
                self.assertEqual(sorted(f.name for f in self.data.iterdir()), before)

    def test_inactive_boot_only_prepares_clean_module_file(self):
        (self.data / 'paused').touch()
        full = self.data / 'hosts.full'
        full.write_text(FULL)
        result = self.run_action('boot-hosts')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'hosts-boot-clean=1')
        self.assertEqual(self.hosts.read_text(), SHIPPING.split('\n', 1)[1])
        self.assertEqual(full.read_text(), FULL)
        self.assertEqual(self.live.read_text(), FOREIGN)
        self.assertEqual(self.info.read_text(), self.root_record)
        self.assertEqual(self.calls(), '')

    def test_no_automatic_unmount_or_overlay_removal(self):
        text = SOURCE.read_text()
        # Only the verified own-mount helper may unmount; no blanket umount in actions.
        helper = text[text.index('mount_clear_or_own() {'):text.index('boot_off_status() {')]
        self.assertIn('own_hosts_mount_source', helper)
        self.assertNotIn('umount /system/etc/hosts', text.replace(helper, ''))
        self.assertNotIn('umount -l /system/etc/hosts', text.replace(helper, ''))
        self.assertNotIn('rm -rf "$DATA/ov"', text)

    def test_actions_refuse_conflict_before_changing_state(self):
        self.foreign_mount(self.live)
        for name in ('whitelist.txt', 'blacklist.txt', 'mirrors.txt'):
            (self.data / name).touch()
        (self.data / 'hosts.full').write_text(FULL)
        (self.data / 'suspend.until').write_text('123\n')
        before = sorted(f.name for f in self.data.iterdir())
        mountinfo = self.info.read_bytes()
        module_stat = self.hosts.stat()
        for action in ('pause', 'resume', 'suspend', 'disable', 'repair', 'stage-hosts', 'boot-hosts'):
            with self.subTest(action=action):
                result = self.run_action(action)
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assertIn('归属未知', result.stderr)
                if action in ('stage-hosts', 'boot-hosts'):
                    self.assertIn('hosts-candidate-pending=1', result.stdout)
                self.assertEqual(self.calls(), '')
                self.assertEqual(sorted(f.name for f in self.data.iterdir()), before)
                self.assertEqual((self.data / 'suspend.until').read_text(), '123\n')
                self.assertEqual((self.data / 'hosts.full').read_text(), FULL)
                self.assertEqual(self.hosts.read_text(), FULL)
                self.assertEqual(self.hosts.stat().st_ino, module_stat.st_ino)
                self.assertEqual(self.live.read_text(), FOREIGN)
                self.assertEqual(self.info.read_bytes(), mountinfo)

    def ksu_parent_overlay(self, target, source, fs='overlay'):
        # 测试脚本把 /system 重定向到临时目录；mountinfo 也必须用同一路径。
        target = {'/system': self.live.parent.parent,
                  '/system/etc': self.live.parent}.get(target, target)
        self.live.write_text(FOREIGN)
        (self.data / 'calls').unlink(missing_ok=True)
        self.info.write_text(self.root_record +
                             f'2 1 0:2 / {target} rw - {fs} {source} rw\n')

    def test_manager_parent_overlay_allows_bind_without_touching_it(self):
        # KSU 元模块（meta-overlayfs 源 KSU、Mountify 源 overlay/KSU/APatch/magisk）
        # 在 /system 或 /system/etc 上建的是父挂载，不归本模块所有，也绝不能卸载；
        # 但必须允许本模块在其上再 bind hosts，否则 KSU 下所有挂载/更新都被误判。
        for target, source in (('/system/etc', 'KSU'), ('/system/etc', 'overlay'),
                               ('/system/etc', 'APatch'), ('/system/etc', 'magisk'),
                               ('/system', 'KSU'), ('/system', 'overlay')):
            with self.subTest(target=target, source=source):
                self.ksu_parent_overlay(target, source)
                before = self.info.read_text()
                result = self.run_function()
                self.assertEqual(result.returncode, 0, (target, source, result.stderr))
                self.assertIn('hosts-visible-matches=1', result.stdout)
                self.assertEqual(self.calls(), self.bind)
                self.assertTrue(self.info.read_text().startswith(before))
                self.assertEqual(self.live.read_text(), FULL)

    def test_unknown_parent_overlay_still_refused(self):
        # 非 overlay 的 /system 挂载本来就不参与父挂载判断；只覆盖真正会被识别的组合。
        for target, source, fs in (('/system/etc', 'foreign', 'overlay'),
                                   ('/system/etc', 'overlay', 'tmpfs'),
                                   ('/system', 'foreign', 'overlay')):
            with self.subTest(target=target, source=source, fs=fs):
                self.ksu_parent_overlay(target, source, fs)
                before = self.info.read_text()
                result = self.run_function()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('归属未知', result.stderr)
                self.assertEqual(self.calls(), '')
                self.assertEqual(self.info.read_text(), before)
                self.assertEqual(self.live.read_text(), FOREIGN)

    def test_ksu_parent_overlay_does_not_make_hosts_mount_clear_pass(self):
        before = self.info.read_text()
        self.ksu_parent_overlay('/system/etc', 'KSU')
        self.info.write_text(self.info.read_text() +
                             f'2 1 0:2 /system/etc/hosts {self.live} ro - ext4 /dev/mock rw\n')
        after = self.info.read_text()
        result = self.run_function('mount_clear')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('归属未知', result.stderr)
        self.assertEqual(self.info.read_text(), after)
        self.assertEqual(self.calls(), '')

    def test_update_replaces_old_deleted_module_mount_with_new_rules(self):
        # 更新后旧 bind 的源路径变成 //deleted；此时必须卸载旧挂载并重挂，
        # 否则“下载全量规则/黑名单”只会一直失败或继续用旧规则。
        full = self.data / 'hosts.full'
        full.write_text(FULL)
        self.live.write_text(FOREIGN)
        deleted = '/adb/modules/ksu_adblock/system/etc/hosts//deleted'
        self.info.write_text(self.root_record +
                             f'2 1 0:2 {deleted} {self.live} ro - ext4 /dev/mock rw\n')
        umount = self.bin / 'umount'
        umount.write_text(
            '#!/bin/sh\necho umount >> "$DATA/calls"\n'
            'awk -v live="$LIVE" \'$0 !~ (" " live " ") {print}\' "$INFO" > "$INFO.t" && mv -fT "$INFO.t" "$INFO"\n')
        umount.chmod(0o755)
        result = self.run_function()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('hosts-visible-matches=1', result.stdout)
        self.assertEqual(self.calls(), 'umount\n' + self.bind)
        self.assertEqual(self.live.read_text(), FULL)

    def test_content_owned_mount_is_unmounted_for_disable(self):
        # 内容与 hosts.full 完全一致的未知来源挂载（KSU/Mountify magic mount）
        # 应视为本模块规则生效，允许卸载以关闭拦截；内容不一致时仍拒绝。
        full = self.data / 'hosts.full'
        full.write_text(FULL)
        self.live.write_text(FULL)
        # source 认不出（不是模块路径），但内容一致
        self.info.write_text(self.root_record +
                             f'2 1 0:2 /some/foreign/source {self.live} ro - ext4 /dev/mock rw\n')
        # 让 umount 成功，便于验证确实执行到卸载
        umount = self.bin / 'umount'
        umount.write_text('#!/bin/sh\necho umount >> "$DATA/calls"\nrm -f "$LIVE"\nexit 0\n')
        umount.chmod(0o755)
        before_live = self.live.read_text()
        result = self.run_function('mount_clear_or_own')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('umount', self.calls())

    def test_content_owned_mount_allows_suspend(self):
        # suspend 与 disable 共用同一归属判断：内容一致的未知挂载应能卸载并暂停。
        full = self.data / 'hosts.full'
        full.write_text(FULL)
        self.live.write_text(FULL)
        self.info.write_text(self.root_record +
                             f'2 1 0:2 /some/foreign/source {self.live} ro - ext4 /dev/mock rw\n')
        umount = self.bin / 'umount'
        umount.write_text('#!/bin/sh\necho umount >> "$DATA/calls"\nrm -f "$LIVE"\nexit 0\n')
        umount.chmod(0o755)
        result = self.run_function('mount_clear_or_own')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('umount', self.calls())

    def test_deleted_module_mount_source_is_recognized(self):
        # 真机证据：KSU magic mount 的挂载源是 .../hosts//deleted（指向已删除旧 inode）。
        # 之前 own_hosts_mount_source 只认无后缀路径，漏了这个标准形态，导致
        # 「归属未知」→ 关不掉、暂停无效。必须识别 //deleted 才能卸载。
        self.info.write_text(self.root_record +
            '2 1 0:2 /adb/modules/ksu_adblock/system/etc/hosts//deleted '
            f'{self.live} ro - ext4 /dev/mock rw\n')
        result = self.run_function('own_hosts_mount_source')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), '/adb/modules/ksu_adblock/system/etc/hosts//deleted')

    def test_rollback_saves_only_candidate_when_mount_is_unknown(self):
        self.foreign_mount(self.live)
        for name in ('whitelist.txt', 'blacklist.txt', 'mirrors.txt'):
            (self.data / name).touch()
        mountinfo = self.info.read_bytes()
        prev = self.data / 'hosts.prev'
        previous = FULL.replace('ads.example.test', 'old.example.test')
        prev.write_text(previous)
        full = self.data / 'hosts.full'
        full.write_text(FULL)
        before = sorted(f.name for f in self.data.iterdir())
        result = self.run_action('rollback')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('hosts-candidate-pending=1', result.stdout)
        self.assertIn('归属未知', result.stderr)
        self.assertEqual(full.read_text(), previous)
        self.assertEqual(prev.read_text(), previous)
        self.assertEqual(self.hosts.read_text(), FULL)
        self.assertEqual(self.live.read_text(), FOREIGN)
        self.assertEqual(self.info.read_bytes(), mountinfo)
        self.assertEqual(self.calls(), '')
        self.assertEqual(sorted(f.name for f in self.data.iterdir()), before)


if __name__ == '__main__':
    unittest.main()
