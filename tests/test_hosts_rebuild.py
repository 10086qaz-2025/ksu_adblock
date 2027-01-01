#!/usr/bin/env python3
"""Isolated regression tests; all Android absolute paths are redirected to tmp."""
import base64
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / "scripts" / "adblock.sh"
CLEAN_HOSTS = '127.0.0.1 localhost\n::1 localhost ip6-localhost\n'
ROOT_MOUNT = '1 0 0:1 / / rw - tmpfs tmpfs rw\n'


class HostsRebuildTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.module = self.root / "module"
        (self.module / "scripts").mkdir(parents=True)
        (self.module / "rules").mkdir()
        self.data = self.root / "state"
        self.data.mkdir()
        self.hosts = self.root / "hosts"
        self.script = self.module / "scripts" / "adblock.sh"
        text = SOURCE.read_text()
        # No reads or writes of actual Android /data, /system or /sdcard paths.
        for prefix in ("/data", "/system", "/system_ext", "/sdcard"):
            text = text.replace(prefix, str(self.root / prefix.lstrip('/')))
        self.mountinfo = self.root / 'mountinfo'
        self.mountinfo.write_text(ROOT_MOUNT)
        text = text.replace('/proc/self/mountinfo', str(self.mountinfo))
        self.script.write_text(text)
        shutil.copyfile(SOURCE.parent / 'whitelist_txn.sh', self.module / 'scripts/whitelist_txn.sh')
        tools = self.root / 'bin'
        tools.mkdir()
        for name in ('mount', 'umount', 'ndc', 'cmd', 'chcon'):
            stub = tools / name
            stub.write_text('#!/bin/sh\ncase ${0##*/} in mount|umount) echo called >> "$TEST_MOUNT_LOG";; esac\nexit 99\n')
            stub.chmod(0o755)
        self.mount_log = self.root / 'mount-called'
        self.env = dict(os.environ, ADB_DATA=str(self.data),
                        ADB_HOSTS=str(self.hosts), ADB_NO_MOUNT="1",
                        TEST_MOUNT_LOG=str(self.mount_log),
                        PATH=str(tools) + ':' + os.environ['PATH'])
        (self.data / "sources.conf").write_text("example|1|Example|builtin:rules/example.txt\n")
        (self.module / "rules" / "example.txt").write_text("ads.example.test\n")
        (self.data / "whitelist.init").touch()
        (self.data / "force_block.txt").touch()

    def rebuild(self):
        result = subprocess.run(["sh", str(self.script), "rebuild"], env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Rules:", result.stdout, result.stderr)
        return result

    def test_micloud_service_domains_are_not_blocked_by_brand_source(self):
        # 复现用户「云备份连不上」：HageZi 小米品牌规则会写 api.micloud.xiaomi.net。
        domains = ['api.micloud.xiaomi.net', 'api.g.micloud.xiaomi.net',
                   'findapi.micloud.xiaomi.net', 'statusapi.micloud.xiaomi.net',
                   'ad.xiaomi.com']
        (self.module / 'rules' / 'xiaomi.txt').write_text('\n'.join(domains) + '\n')
        (self.data / 'sources.conf').write_text('xiaomi|1|Xiaomi|builtin:rules/xiaomi.txt\n')
        (self.data / 'whitelist.init').touch()
        (self.module / 'rules' / 'whitelist.default').write_text(
            'api.micloud.xiaomi.net\n*.micloud.xiaomi.net\n')
        self.rebuild()
        full = (self.data / 'hosts.full').read_text()
        for d in domains[:4]:
            self.assertNotIn('0.0.0.0 ' + d + '\n', full, d)
        self.assertIn('0.0.0.0 ad.xiaomi.com\n', full)

    def test_blacklist_saved_and_built_but_old_system_file_is_reported(self):
        domain = 'manual-block.example.test'
        live = self.root / 'system/etc/hosts'
        live.parent.mkdir(parents=True)
        self.rebuild()
        live.write_bytes((self.data / 'hosts.full').read_bytes())
        old = live.read_bytes()
        self.mountinfo.write_text(ROOT_MOUNT + f'2 1 0:2 /previous {live} ro - tmpfs tmpfs ro\n')
        saved = subprocess.run(['sh', str(SOURCE.parent / 'blacklist.sh'), 'append', domain],
                               env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(saved.returncode, 0, saved.stderr)
        env = dict(self.env, ADB_NO_MOUNT='0')
        applied = subprocess.run(['sh', str(self.script), 'rebuild'], env=env, text=True,
                                 capture_output=True, timeout=30)
        self.assertNotEqual(applied.returncode, 0)
        self.assertIn('hosts-candidate-pending=1', applied.stdout)
        checked = subprocess.run(['sh', str(self.script), 'check-status', domain], env=env,
                                 capture_output=True, text=True, timeout=15)
        self.assertEqual(checked.stdout, 'domain_check=v1\nblacklist=yes\ngenerated=blocked\nlive=absent\nend=1\n')
        self.assertEqual(live.read_bytes(), old)
        self.assertFalse(self.mount_log.exists())

    def test_home_counts_small_and_empty_candidates_not_old_module_hosts(self):
        self.hosts.write_text(''.join(f'0.0.0.0 old{i}.example\n' for i in range(12)))
        full = self.data / 'hosts.full'
        for text, expected in (('127.0.0.1 localhost\n0.0.0.0 one.example\n', 1), ('127.0.0.1 localhost\n', 0)):
            full.write_text(text)
            r = subprocess.run(['sh', str(self.script), 'home'], env=self.env,
                               text=True, capture_output=True, timeout=15)
            self.assertIn(f'\nrules={expected}\n', '\n'+r.stdout)

    def test_auto_update_rejects_invalid_input_and_unsafe_existing_marker(self):
        def auto(arg):
            return subprocess.run(['sh', str(self.script), 'auto', arg], env=self.env,
                                  text=True, capture_output=True, timeout=15).returncode
        marker = self.data / 'auto_update'
        self.assertEqual(auto('1'), 0)
        self.assertTrue(marker.is_file())
        self.assertEqual(auto('bad'), 2)
        self.assertTrue(marker.is_file())
        self.assertEqual(auto('0'), 0)
        self.assertFalse(marker.exists())
        outside = self.root / 'untouched'
        marker.symlink_to(outside)
        self.assertNotEqual(auto('1'), 0)
        self.assertNotEqual(auto('0'), 0)
        self.assertTrue(marker.is_symlink())
        self.assertFalse(outside.exists())

    def test_existing_manager_bind_is_not_changed_by_pause_or_disable(self):
        self.rebuild()
        live = self.root / 'system/etc/hosts'
        live.parent.mkdir(parents=True)
        live.write_bytes((self.data / 'hosts.full').read_bytes())
        self.mountinfo.write_text(ROOT_MOUNT + f'2 1 0:2 /adb/modules/ksu_adblock/system/etc/hosts {live} ro - tmpfs tmpfs ro\n')
        for args in (('pause',), ('suspend', '5'), ('disable',)):
            with self.subTest(command=args[0]):
                r = subprocess.run(['sh', str(self.script), *args], env=self.env,
                                   text=True, capture_output=True, timeout=15)
                self.assertNotEqual(r.returncode, 0)
                self.assertIn('挂载归属未知', r.stderr)
        self.assertFalse(self.mount_log.exists())
        for marker in ('paused', 'suspended', 'disabled'):
            self.assertFalse((self.data / marker).exists())

    def test_manual_blacklist_normalizes_urls_without_overriding_whitelist(self):
        raw = 'HTTPS://Ads.Example.Test.:443/image.png?q=x#fragment\ntracker.example.test.\n'
        raw += 'https://example.test.evil.test@allow.example.test/\nhttps://bad.example.test:00000/a\nhttps://192.0.2.1/a\n'
        raw += 'https://allow.example.test/ads\n-.excluded.example.test\n'
        (self.data / 'blacklist.txt').write_text(raw)
        (self.data / 'whitelist.txt').write_text('allow.example.test\n')
        self.rebuild()
        full = (self.data / 'hosts.full').read_text().splitlines()
        self.assertIn('0.0.0.0 ads.example.test', full)
        self.assertIn('0.0.0.0 tracker.example.test', full)
        self.assertNotIn('0.0.0.0 allow.example.test', full)
        self.assertNotIn('0.0.0.0 example.test.evil.test', full)
        self.assertNotIn('0.0.0.0 bad.example.test', full)
        self.assertNotIn('0.0.0.0 192.0.2.1', full)
        self.assertNotIn('0.0.0.0 excluded.example.test', full)
        self.assertEqual((self.data / 'blacklist.txt').read_text(), raw)

    def test_unreadable_blacklist_preserves_previous_candidate(self):
        self.rebuild()
        full = self.data / 'hosts.full'
        previous = full.read_bytes()
        blacklist = self.data / 'blacklist.txt'
        blacklist.unlink()
        foreign = self.root / 'foreign'
        foreign.write_text('foreign.example.test\n')
        stamp = foreign.stat().st_mtime_ns
        blacklist.symlink_to(foreign)
        result = subprocess.run(['sh', str(self.script), 'rebuild'], env=self.env,
                                capture_output=True, text=True, timeout=15)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('黑名单读取失败', result.stderr)
        self.assertEqual(full.read_bytes(), previous)
        self.assertEqual(foreign.stat().st_mtime_ns, stamp)

    def test_identical_rebuild_preserves_manager_hosts_inode(self):
        full = self.data / 'hosts.full'
        self.assertIn('apply-deferred', self.rebuild().stdout)
        self.assertFalse(self.hosts.exists())
        self.hosts.write_bytes(full.read_bytes())
        old_inode = self.hosts.stat().st_ino
        content = self.hosts.read_bytes()
        self.rebuild()
        self.assertEqual(full.read_bytes(), content)
        self.assertEqual(self.hosts.read_bytes(), content)
        self.assertEqual(self.hosts.stat().st_ino, old_inode)
        self.assertFalse(self.mount_log.exists())

    def test_changed_rebuild_atomically_replaces_only_full_candidate(self):
        full = self.data / 'hosts.full'
        self.rebuild()
        self.hosts.write_bytes(full.read_bytes())
        manager_inode = self.hosts.stat().st_ino
        with full.open('rb') as old:
            old_full_inode = os.fstat(old.fileno()).st_ino
            old_content = old.read()
            (self.module / 'rules/example.txt').write_text('different.example.test\n')
            self.rebuild()
            self.assertNotEqual(full.stat().st_ino, old_full_inode)
            self.assertIn(b'0.0.0.0 different.example.test', full.read_bytes())
            old.seek(0)
            self.assertEqual(old.read(), old_content)
        self.assertEqual(self.hosts.stat().st_ino, manager_inode)
        self.assertEqual(self.hosts.read_bytes(), old_content)
        self.assertFalse(self.mount_log.exists())

    def test_10007_exceptions_can_remove_entire_source(self):
        (self.data / 'sources.conf').write_text('ling10007|1|Example|https://example.invalid/list\n')
        (self.data / 'lists').mkdir(exist_ok=True)
        (self.data / 'lists/ling10007.txt').write_text('shared.example.test\n')
        (self.module / 'rules/ling10007_except.txt').write_text('shared.example.test\n')
        self.rebuild()
        self.assertNotIn('0.0.0.0 shared.example.test', (self.data / 'hosts.full').read_text())

    def test_10007_exception_does_not_whitelist_other_sources(self):
        (self.data / 'sources.conf').write_text('ling10007|1|Example|https://example.invalid/list\nother|1|Other|builtin:rules/example.txt\n')
        (self.data / 'lists').mkdir(exist_ok=True)
        (self.data / 'lists/ling10007.txt').write_text('shared.example.test\n')
        (self.module / 'rules/ling10007_except.txt').write_text('shared.example.test\n')
        (self.module / 'rules/example.txt').write_text('shared.example.test\n')
        self.rebuild()
        self.assertIn('0.0.0.0 shared.example.test', (self.data / 'hosts.full').read_text())

    def test_paused_rebuild_updates_full_but_keeps_live_clean(self):
        (self.data / "paused").touch()
        self.hosts.write_text(CLEAN_HOSTS)
        old_inode = self.hosts.stat().st_ino
        self.rebuild()
        self.assertIn("0.0.0.0 ads.example.test", (self.data / "hosts.full").read_text())
        self.assertEqual(self.hosts.read_text(), CLEAN_HOSTS)
        self.assertEqual(self.hosts.stat().st_ino, old_inode)
        self.assertTrue((self.data / "paused").exists())

    def test_disabled_rebuild_preserves_full_and_manager_hosts(self):
        (self.data / "disabled").touch()
        old = "0.0.0.0 previous.example.test\n"
        (self.data / "hosts.full").write_text(old)
        self.hosts.write_text("old live content\n")
        old_inode = self.hosts.stat().st_ino
        self.rebuild()
        self.assertEqual((self.data / "hosts.full").read_text(), old)
        self.assertEqual(self.hosts.read_text(), "old live content\n")
        self.assertEqual(self.hosts.stat().st_ino, old_inode)
        self.assertTrue((self.data / "disabled").exists())

    def test_write_hosts_rejects_missing_and_empty_without_truncating(self):
        text = self.script.read_text()
        start = text.index("write_hosts() {")
        end = text.index("\n}\n", start) + 3
        function = text[start:end]
        empty = self.root / "empty"
        empty.touch()
        for source in (self.root / "missing", empty):
            with self.subTest(source=source.name):
                self.hosts.write_text("keep existing hosts\n")
                result = subprocess.run(["sh", "-c", function + '\nwrite_hosts "$1"',
                                         "test", str(source)], env=self.env | {"HOSTS": str(self.hosts)},
                                        text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.hosts.read_text(), "keep existing hosts\n")

    def test_pause_prepares_clean_disk_file_without_binding(self):
        live = self.root / 'system/etc/hosts'
        live.parent.mkdir(parents=True)
        for contents in ('0.0.0.0 old.example.test\n', CLEAN_HOSTS):
            with self.subTest(live_contents=contents):
                live.write_text(contents)
                self.hosts.write_text('0.0.0.0 old.example.test\n')
                with self.hosts.open() as old:
                    result = subprocess.run(['sh', str(self.script), 'pause'],
                                            env=self.env | {'ADB_NO_MOUNT': '0'},
                                            text=True, capture_output=True)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertNotEqual(self.hosts.stat().st_ino, os.fstat(old.fileno()).st_ino)
                    self.assertEqual(old.read(), '0.0.0.0 old.example.test\n')
                self.assertEqual(self.hosts.read_text(), CLEAN_HOSTS)
                self.assertEqual(live.read_text(), contents)
                self.assertFalse(self.mount_log.exists())
                (self.data / 'paused').unlink()

    def test_pause_rejects_conflicting_existing_mount(self):
        live = self.root / 'system/etc/hosts'
        live.parent.mkdir(parents=True)
        live.write_text('foreign mounted hosts\n')
        self.mountinfo.write_text(ROOT_MOUNT + f'2 1 0:2 / {live} rw - tmpfs tmpfs rw\n')
        self.hosts.write_text('old manager hosts\n')
        result = subprocess.run(['sh', str(self.script), 'pause'],
                                env=self.env | {'ADB_NO_MOUNT': '0'}, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('挂载归属未知', result.stderr)
        self.assertEqual(live.read_text(), 'foreign mounted hosts\n')
        self.assertEqual(self.hosts.read_text(), 'old manager hosts\n')
        self.assertFalse((self.data / 'paused').exists())
        self.assertFalse(self.mount_log.exists())

    def test_pause_disk_write_failure_can_be_retried(self):
        self.hosts.mkdir()
        def pause():
            return subprocess.run(['sh', str(self.script), 'pause'],
                                  env=self.env | {'ADB_NO_MOUNT': '0'}, text=True, capture_output=True)
        result = pause()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('pause-failed', result.stdout)
        self.assertFalse((self.data / 'paused').exists())
        self.assertTrue(self.hosts.is_dir())
        self.hosts.rmdir()
        result = pause()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.data / 'paused').exists())
        self.assertEqual(self.hosts.read_text(), CLEAN_HOSTS)
        self.assertFalse(self.mount_log.exists())

    def test_resume_mount_failure_preserves_pause_marker(self):
        text = self.script.read_text()
        start = text.index('mount_now() {')
        end = text.index('\n}\n\n# 重建锁', start) + 3
        self.script.write_text(text[:start] + 'mount_now() { return 1; }\n' + text[end:])
        (self.data / 'paused').touch()
        (self.data / 'hosts.full').write_text('0.0.0.0 ads.example.test\n')
        self.hosts.write_text('clean\n')
        result = subprocess.run(['sh', str(self.script), 'resume'],
                                env=self.env | {'ADB_NO_MOUNT': '0'}, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('resume-mount-failed', result.stdout)
        self.assertTrue((self.data / 'paused').exists())

    def write_rollback_fixture(self):
        previous = '# ksu_adblock\n0.0.0.0 previous.example.test\n'
        backup = self.data / 'hosts.prev'
        backup.write_text(previous)
        backup.chmod(0o644)
        return previous

    @unittest.skipUnless(os.geteuid() == 0, 'validated backup must be root-owned')
    def test_rollback_survives_pause_and_no_mount_resume(self):
        previous = self.write_rollback_fixture()
        newer = '# ksu_adblock\n0.0.0.0 newer.example.test\n'
        (self.data / 'hosts.full').write_text(newer)
        self.hosts.write_text(newer)
        for action, manager_hosts in (('rollback', newer), ('pause', CLEAN_HOSTS), ('resume', CLEAN_HOSTS)):
            result = subprocess.run(['sh', str(self.script), action], env=self.env,
                                    text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, (action, result.stdout, result.stderr))
            self.assertEqual((self.data / 'hosts.full').read_text(), previous)
            self.assertEqual(self.hosts.read_text(), manager_hosts)
            self.assertEqual((self.data / 'paused').exists(), action == 'pause')
        self.assertFalse(self.mount_log.exists())

    @unittest.skipUnless(os.geteuid() == 0, 'validated backup must be root-owned')
    def test_rollback_while_paused_keeps_live_hosts_clean(self):
        previous = self.write_rollback_fixture()
        (self.data / 'hosts.full').write_text('0.0.0.0 newer.example.test\n')
        (self.data / 'paused').touch()
        self.hosts.write_text('127.0.0.1 localhost\n')
        result = subprocess.run(['sh', str(self.script), 'rollback'], env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.hosts.read_text(), '127.0.0.1 localhost\n')
        self.assertEqual((self.data / 'hosts.full').read_text(), previous)
        self.assertTrue((self.data / 'paused').exists())
        self.assertIn('apply-deferred', result.stdout)

    def test_default_whitelist_removed_then_readded_forced_domain(self):
        domain = 'ads.example.test'
        (self.module / 'rules/whitelist.default').write_text(domain + '\n')
        (self.data / 'whitelist.txt').write_text(domain + '\n')
        (self.data / 'force_block.txt').write_text(domain + '\n')
        for value in ('', domain + '\n'):
            encoded = base64.b64encode(value.encode()).decode()
            result = subprocess.run(['sh', str(self.script), 'wl_save', encoded], env=self.env,
                                    text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            blocked = '0.0.0.0 ' + domain in (self.data / 'hosts.full').read_text()
            self.assertEqual(blocked, not bool(value))
        self.assertIn(domain, (self.data / 'whitelist.manual.txt').read_text())

    def test_removed_default_stays_removed_but_new_default_protects_upgrade(self):
        defaults = self.module / 'rules/whitelist.default'
        defaults.write_text('ads.example.test\n')
        (self.data / 'whitelist.txt').write_text('ads.example.test\n')
        result = subprocess.run(['sh', str(self.script), 'wl_save', ''], env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('0.0.0.0 ads.example.test', (self.data / 'hosts.full').read_text())
        defaults.write_text('ads.example.test\nnewly-protected.example.test\n')
        (self.module / 'rules/example.txt').write_text('ads.example.test\nnewly-protected.example.test\n')
        self.rebuild()
        full = (self.data / 'hosts.full').read_text()
        self.assertIn('0.0.0.0 ads.example.test', full)
        self.assertNotIn('0.0.0.0 newly-protected.example.test', full)

    def test_old_dead_build_lock_is_reclaimed(self):
        lock = self.data / 'build.lock'
        lock.mkdir()
        (lock / 'pid').write_text('99999999\n')
        old = 1000000000
        os.utime(lock / 'pid', (old, old))
        os.utime(lock, (old, old))
        self.rebuild()
        self.assertFalse(lock.exists(), '超过 30 分钟且持有者已退出的锁应被回收')

    def test_old_live_build_lock_is_not_reclaimed(self):
        text = self.script.read_text().replace('[ "$_i" -ge 120 ]', '[ "$_i" -ge 2 ]')
        self.script.write_text(text)
        holder = subprocess.Popen(['bash', '-c', 'exec -a adblock-test sleep 10'])
        def stop_holder():
            if holder.poll() is None:
                holder.terminate()
            holder.wait(timeout=5)
        self.addCleanup(stop_holder)
        lock = self.data / 'build.lock'
        lock.mkdir()
        (lock / 'pid').write_text(str(holder.pid))
        old = 1000000000
        os.utime(lock / 'pid', (old, old))
        os.utime(lock, (old, old))
        result = subprocess.run(['sh', str(self.script), 'rebuild'], env=self.env,
                                text=True, capture_output=True, timeout=10)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('build-lock-timeout', result.stderr)
        self.assertTrue(lock.is_dir())

    def test_build_lock_timeout_never_removes_live_owner(self):
        # 缩短测试等待时间；进程名模拟正在持锁的 adblock 脚本。
        text = self.script.read_text().replace('[ "$_i" -ge 120 ]', '[ "$_i" -ge 2 ]')
        self.script.write_text(text)
        holder = subprocess.Popen(['bash', '-c', 'exec -a adblock-test sleep 10'])
        def stop_holder():
            if holder.poll() is None:
                holder.terminate()
            holder.wait(timeout=5)
        self.addCleanup(stop_holder)
        lock = self.data / 'build.lock'
        lock.mkdir()
        (lock / 'pid').write_text(str(holder.pid))
        result = subprocess.run(['sh', str(self.script), 'rebuild'], env=self.env,
                                text=True, capture_output=True, timeout=10)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('build-lock-timeout', result.stderr)
        self.assertEqual((lock / 'pid').read_text(), str(holder.pid))

    def test_unconfirmed_build_lock_is_never_reclaimed(self):
        text = self.script.read_text().replace('[ "$_i" -ge 120 ]', '[ "$_i" -ge 2 ]')
        self.script.write_text(text)
        lock = self.data / 'build.lock'
        lock.mkdir()
        for owner in ('', '99999999'):
            with self.subTest(owner=owner):
                if owner:
                    (lock / 'pid').write_text(owner)
                result = subprocess.run(['sh', str(self.script), 'rebuild'], env=self.env,
                                        text=True, capture_output=True, timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('build-lock-timeout', result.stderr)
                self.assertTrue(lock.is_dir())

    def test_termination_cleans_only_own_build_lock(self):
        text = self.script.read_text().replace('  BUILD_LOCKED=1\n',
            '  BUILD_LOCKED=1\n  : > "$TEST_LOCK_READY"\n  while :; do sleep 0.05; done\n', 1)
        self.script.write_text(text)
        marker = self.root / 'lock-ready'
        proc = subprocess.Popen(['sh', str(self.script), 'rebuild'],
                                env=dict(self.env, TEST_LOCK_READY=str(marker)),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            import time
            deadline = time.monotonic() + 8
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(.02)
            self.assertTrue(marker.exists())
            proc.terminate()
            proc.communicate(timeout=8)
            self.assertNotEqual(proc.returncode, 0)
            self.assertFalse((self.data / 'build.lock').exists())
        finally:
            if proc.poll() is None:
                proc.kill(); proc.communicate()


if __name__ == "__main__":
    unittest.main()
