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
        self.script.write_text(text)
        shutil.copyfile(SOURCE.parent / 'whitelist_txn.sh', self.module / 'scripts/whitelist_txn.sh')
        self.env = dict(os.environ, ADB_DATA=str(self.data),
                        ADB_HOSTS=str(self.hosts), ADB_NO_MOUNT="1")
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

    @unittest.skipUnless(os.geteuid() == 0, 'owned module target requires root')
    def test_identical_rebuild_preserves_module_hosts_inode(self):
        self.rebuild()
        old_inode = self.hosts.stat().st_ino
        content = self.hosts.read_bytes()
        self.rebuild()
        self.assertEqual(self.hosts.read_bytes(), content)
        self.assertEqual(self.hosts.stat().st_ino, old_inode)

    def test_changed_rebuild_keeps_old_inode_untouched(self):
        self.rebuild()
        with self.hosts.open('rb') as old:
            old_inode = os.fstat(old.fileno()).st_ino
            old_content = old.read()
            (self.module / 'rules/example.txt').write_text('different.example.test\n')
            self.rebuild()
            self.assertNotEqual(self.hosts.stat().st_ino, old_inode)
            old.seek(0)
            self.assertEqual(old.read(), old_content)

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
        self.hosts.write_text("old live content\n")
        self.rebuild()
        self.assertIn("0.0.0.0 ads.example.test", (self.data / "hosts.full").read_text())
        self.assertEqual(self.hosts.read_text(), (self.data / "hosts.clean").read_text())
        self.assertNotIn("ads.example.test", self.hosts.read_text())
        self.assertTrue((self.data / "paused").exists())

    def test_disabled_rebuild_preserves_full_and_writes_clean(self):
        (self.data / "disabled").touch()
        old = "0.0.0.0 previous.example.test\n"
        (self.data / "hosts.full").write_text(old)
        self.hosts.write_text("old live content\n")
        self.rebuild()
        self.assertEqual((self.data / "hosts.full").read_text(), old)
        self.assertEqual(self.hosts.read_text(), (self.data / "hosts.clean").read_text())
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

    def test_pause_remounts_when_live_file_is_a_different_copy(self):
        # 模拟旧挂载指向 hosts.full：替换 mount_now 为纯文件桩，绝不调用真实 mount。
        text = self.script.read_text()
        start = text.index('mount_now() {')
        end = text.index('\n}\n\n# 重建锁', start) + 3
        text = text[:start] + '''mount_now() {
          printf called > "$DATA/mount-called"
          cp "$HOSTS" "$TEST_SYSTEM_HOSTS"
        }
''' + text[end:]
        self.script.write_text(text)
        live = self.root / 'system/etc/hosts'
        live.parent.mkdir(parents=True)
        live.write_text('0.0.0.0 old.example.test\n')
        self.hosts.write_text('0.0.0.0 old.example.test\n')
        env = self.env | {'ADB_NO_MOUNT': '0', 'TEST_SYSTEM_HOSTS': str(live)}
        result = subprocess.run(['sh', str(self.script), 'pause'], env=env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.data / 'mount-called').exists())
        self.assertEqual(live.read_text(), (self.data / 'hosts.clean').read_text())

    def test_pause_does_not_remount_when_live_file_is_already_clean(self):
        text = self.script.read_text()
        start = text.index('mount_now() {')
        end = text.index('\n}\n\n# 重建锁', start) + 3
        self.script.write_text(text[:start] + 'mount_now() { touch "$DATA/mount-called"; }\n' + text[end:])
        live = self.root / 'system/etc/hosts'
        live.parent.mkdir(parents=True)
        clean = '127.0.0.1 localhost\n::1 localhost ip6-localhost\n'
        live.write_text(clean)
        self.hosts.write_text('old hosts\n')
        env = self.env | {'ADB_NO_MOUNT': '0'}
        result = subprocess.run(['sh', str(self.script), 'pause'], env=env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.data / 'mount-called').exists())

    def test_pause_mount_failure_can_be_retried(self):
        text = self.script.read_text()
        start = text.index('mount_now() {')
        end = text.index('\n}\n\n# 重建锁', start) + 3
        self.script.write_text(text[:start] + 'mount_now() { return 1; }\n' + text[end:])
        live = self.root / 'system/etc/hosts'
        live.parent.mkdir(parents=True)
        live.write_text('old hosts\n')
        self.hosts.write_text('old hosts\n')
        result = subprocess.run(['sh', str(self.script), 'pause'],
                                env=self.env | {'ADB_NO_MOUNT': '0'}, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('pause-mount-failed', result.stdout)
        self.assertFalse((self.data / 'paused').exists())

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

    def test_rollback_survives_pause_and_resume(self):
        previous = '0.0.0.0 previous.example.test\n'
        (self.data / 'hosts.prev').write_text(previous)
        (self.data / 'hosts.full').write_text('0.0.0.0 newer.example.test\n')
        self.hosts.write_text('0.0.0.0 newer.example.test\n')
        for action in ('rollback', 'pause', 'resume'):
            result = subprocess.run(['sh', str(self.script), action], env=self.env,
                                    text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, (action, result.stdout, result.stderr))
        self.assertEqual((self.data / 'hosts.full').read_text(), previous)
        self.assertEqual(self.hosts.read_text(), previous)

    def test_rollback_while_paused_keeps_live_hosts_clean(self):
        previous = '0.0.0.0 previous.example.test\n'
        (self.data / 'hosts.prev').write_text(previous)
        (self.data / 'hosts.full').write_text('0.0.0.0 newer.example.test\n')
        (self.data / 'paused').touch()
        self.hosts.write_text('127.0.0.1 localhost\n')
        result = subprocess.run(['sh', str(self.script), 'rollback'], env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.hosts.read_text(), '127.0.0.1 localhost\n')
        self.assertEqual((self.data / 'hosts.full').read_text(), previous)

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
