import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]


class BrandUpgradeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        self.data = self.root / 'data'
        (self.mod / 'rules').mkdir(parents=True)
        (self.mod / 'scripts').mkdir()
        (self.mod / 'system/etc').mkdir(parents=True)
        shutil.copy(ROOT / 'customize.sh', self.mod / 'customize.sh')
        shutil.copy(ROOT / 'rules/sources.default', self.mod / 'rules/sources.default')
        (self.mod / 'rules/firewall.default.conf').write_text('default-rule\n')
        (self.mod / 'module.prop').write_text('id=test\n')
        (self.mod / 'scripts/adblock.sh').write_text('#!/bin/sh\nexit 0\n')
        self.data.mkdir()

    def install(self):
        env = dict(os.environ, ADB_DATA=str(self.data), MODPATH=str(self.mod),
                   KSU='', APATCH='', MAGISK_VER='')
        subprocess.run(['sh', '-c', 'ui_print() { :; }; set_perm() { :; }; '
                        'set_perm_recursive() { :; }; . "$MODPATH/customize.sh"'],
                       env=env, check=True, capture_output=True, text=True)

    def test_upgrade_preserves_source_file_even_without_downloads(self):
        original = 'xiaomi|1|已选品牌|https://example.test/list\ncustom_x|0|自定义|https://example.test\n'
        (self.data / 'sources.conf').write_text(original)
        self.install()
        self.assertEqual((self.data / 'sources.conf').read_text(), original)

    def test_upgrade_with_cached_rules_preserves_switch(self):
        (self.data / 'lists').mkdir()
        (self.data / 'lists/xiaomi.txt').write_text('ad.example.test\n')
        original = 'xiaomi|1|品牌|https://example.test\nvivo|0|品牌|https://example.test\n'
        (self.data / 'sources.conf').write_text(original)
        self.install()
        self.assertEqual((self.data / 'sources.conf').read_text(), original)

    def test_missing_config_initialized_on_fresh_or_cached_install(self):
        for cached in (False, True):
            with self.subTest(cached=cached):
                conf = self.data / 'sources.conf'
                conf.unlink(missing_ok=True)
                if cached:
                    (self.data / 'lists').mkdir(exist_ok=True)
                    (self.data / 'lists/old.txt').write_text('old.example.test\n')
                self.install()
                self.assertEqual(conf.read_bytes(), b'#ksu-sources-schema=1\n' + (self.mod / 'rules/sources.default').read_bytes())

    def test_empty_config_is_not_overwritten(self):
        (self.data / 'sources.conf').touch()
        self.install()
        self.assertEqual((self.data / 'sources.conf').read_bytes(), b'')

    def test_firewall_config_preserves_existing_empty_and_symlink(self):
        conf = self.data / 'firewall.conf'
        conf.touch()
        self.install()
        self.assertEqual(conf.read_bytes(), b'')
        conf.unlink()
        conf.symlink_to(self.root / 'missing-target')
        self.install()
        self.assertTrue(conf.is_symlink())
        self.assertFalse((self.root / 'missing-target').exists())

    def test_firewall_config_initialized_only_when_missing(self):
        self.install()
        self.assertEqual((self.data / 'firewall.conf').read_text(), 'default-rule\n')

    def test_install_messages_do_not_promise_mount_or_pause(self):
        env = dict(os.environ, ADB_DATA=str(self.data), MODPATH=str(self.mod),
                   KSU='true', APATCH='', MAGISK_VER='')
        result = subprocess.run(['sh', '-c', 'ui_print() { echo "$*"; }; set_perm() { :; }; '
                                 'set_perm_recursive() { :; }; . "$MODPATH/customize.sh"'],
                                env=env, check=True, capture_output=True, text=True)
        self.assertIn('归属不明的现有挂载可能阻止生效', result.stdout)
        self.assertIn('自检不能证明实际广告拦截', result.stdout)
        self.assertIn('未知挂载可能阻止操作', result.stdout)
        self.assertNotIn('确认 9 项全绿', result.stdout)

    def test_firewall_config_created_during_install_is_not_overwritten(self):
        bindir = self.root / 'bin'
        bindir.mkdir()
        ln = bindir / 'ln'
        ln.write_text('#!/bin/sh\nprintf "concurrent-user-config\\n" > "$ADB_DATA/firewall.conf"\nexec /bin/ln "$@"\n')
        ln.chmod(0o755)
        env = dict(os.environ, ADB_DATA=str(self.data), MODPATH=str(self.mod),
                   KSU='', APATCH='', MAGISK_VER='', PATH=str(bindir) + ':' + os.environ['PATH'])
        subprocess.run(['sh', '-c', 'ui_print() { :; }; set_perm() { :; }; '
                        'set_perm_recursive() { :; }; . "$MODPATH/customize.sh"'],
                       env=env, check=True, capture_output=True, text=True)
        self.assertEqual((self.data / 'firewall.conf').read_text(), 'concurrent-user-config\n')
        self.assertEqual(list(self.data.glob('.firewall.conf.*')), [])

    def test_firewall_directory_created_during_install_stays_untouched(self):
        bindir = self.root / 'bin'
        bindir.mkdir()
        ln = bindir / 'ln'
        ln.write_text('#!/bin/sh\nmkdir "$ADB_DATA/firewall.conf"\nexec /bin/ln "$@"\n')
        ln.chmod(0o755)
        env = dict(os.environ, ADB_DATA=str(self.data), MODPATH=str(self.mod),
                   KSU='', APATCH='', MAGISK_VER='', PATH=str(bindir) + ':' + os.environ['PATH'])
        subprocess.run(['sh', '-c', 'ui_print() { :; }; set_perm() { :; }; '
                        'set_perm_recursive() { :; }; . "$MODPATH/customize.sh"'],
                       env=env, check=True, capture_output=True, text=True)
        self.assertEqual(list((self.data / 'firewall.conf').iterdir()), [])
        self.assertEqual(list(self.data.glob('.firewall.conf.*')), [])

    def test_unsupported_link_option_warns_and_does_not_create_config(self):
        bindir = self.root / 'bin'
        bindir.mkdir()
        ln = bindir / 'ln'
        ln.write_text('#!/bin/sh\nexit 1\n')
        ln.chmod(0o755)
        env = dict(os.environ, ADB_DATA=str(self.data), MODPATH=str(self.mod),
                   KSU='', APATCH='', MAGISK_VER='', PATH=str(bindir) + ':' + os.environ['PATH'])
        result = subprocess.run(['sh', '-c', 'ui_print() { echo "$*"; }; set_perm() { :; }; '
                                 'set_perm_recursive() { :; }; . "$MODPATH/customize.sh"'],
                                env=env, check=True, capture_output=True, text=True)
        self.assertIn('防火墙默认配置未创建', result.stdout)
        self.assertFalse((self.data / 'firewall.conf').exists())
        self.assertEqual(list(self.data.glob('.firewall.conf.*')), [])

    def test_parallel_source_set_and_sync_are_serialized(self):
        # 用临时副本禁用 Android 绝对路径探测，整个测试不访问真实 /data。
        script = (ROOT / 'scripts/adblock.sh').read_text()
        script = script.replace('/data/adb/', str(self.root / 'no-android') + '/')
        (self.mod / 'scripts/adblock.sh').write_text(script)
        self.data.joinpath('sources.conf').write_text(
            'xiaomi|0|旧名称|https://old.test\n')
        boot_id = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        lock = self.data / ('sources.lock.' + boot_id)
        lock.mkdir()
        bindir = self.root / 'bin'
        bindir.mkdir()
        marker = self.root / 'attempted'
        mkdir = bindir / 'mkdir'
        mkdir.write_text('#!/bin/sh\ncase "$*" in *sources.lock*) '
                         ': > "$MARKER";; esac\nexec /bin/mkdir "$@"\n')
        mkdir.chmod(0o755)
        env = dict(os.environ, ADB_DATA=str(self.data),
                   ADB_HOSTS=str(self.root / 'hosts'), MARKER=str(marker),
                   PATH=str(bindir) + ':' + os.environ['PATH'])
        proc = subprocess.Popen(['sh', str(self.mod / 'scripts/adblock.sh'),
                                 'source_set', 'xiaomi', '1'], env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(lambda: proc.poll() is None and proc.kill())
        deadline = time.monotonic() + 5
        while not marker.exists() and time.monotonic() < deadline:
            time.sleep(.01)
        self.assertTrue(marker.exists(), 'source_set 未尝试获取锁')
        self.assertIsNone(proc.poll())
        lock.rmdir()
        readers = [subprocess.Popen(['sh', str(self.mod / 'scripts/adblock.sh'),
                                     'sources'], env=env, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE) for _ in range(4)]
        for p in [proc, *readers]:
            out, err = p.communicate(timeout=15)
            self.assertEqual(p.returncode, 0, (out, err))
        lines = self.data.joinpath('sources.conf').read_text().splitlines()
        self.assertEqual([line.split('|')[1] for line in lines
                          if line.startswith('xiaomi|')], ['1'])
        self.assertFalse(lock.exists())

    def test_lock_from_previous_boot_does_not_block_or_get_deleted(self):
        script = (ROOT / 'scripts/adblock.sh').read_text()
        script = script.replace('/data/adb/', str(self.root / 'no-android') + '/')
        target = self.mod / 'scripts/adblock.sh'
        target.write_text(script)
        old_lock = self.data / 'sources.lock.00000000-0000-0000-0000-000000000000'
        old_lock.mkdir()
        env = dict(os.environ, ADB_DATA=str(self.data), ADB_HOSTS=str(self.root / 'hosts'))
        result = subprocess.run(['sh', str(target), 'source_set', 'xiaomi', '1'],
                                env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('xiaomi|1|', (self.data / 'sources.conf').read_text())
        self.assertTrue(old_lock.exists())


if __name__ == '__main__':
    unittest.main()
