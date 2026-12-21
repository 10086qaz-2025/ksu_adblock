import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'skiprules.sh'


class Transactions(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        (self.root / 'scripts').mkdir()
        shutil.copy(SCRIPT, self.root / 'scripts' / 'skiprules.sh')
        self.data = self.root / 'data'
        self.env = dict(os.environ, ADB_DATA=str(self.data))

    def tearDown(self):
        self.tmp.cleanup()

    def run_cmd(self, *args, input=None, env=None):
        return subprocess.run(['sh', str(self.root / 'scripts' / 'skiprules.sh'), *args],
                              input=input, text=True, capture_output=True, env=env or self.env)

    def snapshot(self):
        return {str(p.relative_to(self.data)): p.read_bytes()
                for p in self.data.rglob('*') if p.is_file()
                and p.name not in ('skipapk.install_error', 'skipapk.sync_error',
                                   'skipapk.errors.log')}

    def test_concurrent_add(self):
        def add(i):
            return self.run_cmd('add', 'jtj', str(i), input=f'pkg{i}|word{i}\n')
        with ThreadPoolExecutor(max_workers=12) as pool:
            results = list(pool.map(add, range(12)))
        self.assertTrue(all(r.returncode == 0 for r in results), [r.stdout for r in results])
        self.assertEqual(len(list((self.data / 'ruleset').glob('*.meta'))), 12)
        self.assertEqual(len((self.data / 'skip_rules.txt').read_text().splitlines()), 12)
        self.assertEqual((self.data / 'ruleset' / 'seq').read_text().strip(), '12')

    def test_list_zero_keywords_is_one_valid_line(self):
        source = SCRIPT.read_text()
        for prefix in ('/data', '/system', '/sdcard', '/storage', '/proc'):
            source = source.replace(prefix, str(self.root / ('shadow-' + prefix[1:])))
        (self.root / 'scripts' / 'skiprules.sh').write_text(source)
        rules = self.data / 'ruleset'
        rules.mkdir(parents=True)
        (rules / 'r1.meta').write_text('旧规则|jtj|1|now\n')
        (rules / 'r1.txt').write_text('# 暂无有效关键词\n')
        result = self.run_cmd('list')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ['r1|旧规则|jtj|1|0'])

    def test_list_order_metadata_is_data_and_counts(self):
        rules = self.data / 'ruleset'
        rules.mkdir(parents=True)
        marker = self.root / 'executed'
        (rules / 'r2.meta').write_text(f'$(touch {marker})|gkd|0|date\n')
        (rules / 'r2.txt').write_text('#PAIRv1|pkg|广告|跳过\nplain\npkg|跳过')
        (rules / 'r10.meta').write_text('中文 名称|jtj|1|date')
        (rules / 'r10.txt').write_text('no separator\n')
        (rules / 'r1.meta').write_text('empty|jtj|1|date\n')
        result = self.run_cmd('list')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            'r1|empty|jtj|1|0', 'r10|中文 名称|jtj|1|0',
            f'r2|$(touch {marker})|gkd|0|2'])
        self.assertFalse(marker.exists())

    def test_versioned_pair_survives_merge_and_can_be_disabled(self):
        pair = '#PAIRv1|com.jingdong.app.mall|开屏广告|跳过\n'
        result = self.run_cmd('add', 'jtj', 'pair', input=pair)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(pair, (self.data / 'skip_rules.txt').read_text())
        self.assertEqual(self.run_cmd('toggle', 'r1', '0').returncode, 0)
        self.assertNotIn(pair, (self.data / 'skip_rules.txt').read_text())

    def test_sync_failure_rolls_back(self):
        self.assertEqual(self.run_cmd('add', 'jtj', 'one', input='pkg|one\n').returncode, 0)
        before = self.snapshot()
        (self.root / 'scripts' / 'skipapk.sh').write_text('#!/bin/sh\nexit 1\n')
        for args in [('toggle', 'r1', '0'), ('del', 'r1'), ('src', 'gkd'), ('apply',), ('add', 'gkd', 'two')]:
            result = self.run_cmd(*args, input='pkg|two\n')
            self.assertNotEqual(result.returncode, 0, args)
            self.assertEqual(self.snapshot(), before, args)

    def test_failed_mv_rolls_back(self):
        self.assertEqual(self.run_cmd('add', 'jtj', 'one', input='pkg|one\n').returncode, 0)
        before = self.snapshot()
        bindir = self.root / 'bin'
        bindir.mkdir()
        mv = bindir / 'mv'
        mv.write_text('#!/bin/sh\nexit 1\n')
        mv.chmod(0o755)
        env = dict(self.env, PATH=str(bindir) + os.pathsep + self.env['PATH'])
        result = self.run_cmd('rename', 'r1', 'new', env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.snapshot(), before)

    def test_added_identifier_is_new_rule_even_after_lexical_reordering(self):
        for i in range(1, 11):
            result = self.run_cmd('add', 'jtj', str(i), input=f'pkg{i}|word{i}\n')
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn(f'added:r{i}:1', result.stdout)

    def test_deleting_last_rule_synchronizes_empty_file(self):
        shutil.copy(SCRIPT.parent / 'skipapk.sh', self.root / 'scripts/skipapk.sh')
        env = dict(self.env, ADB_EXT=str(self.root / 'apk-files'))
        self.assertEqual(self.run_cmd('add', 'jtj', 'one', input='pkg|one\n', env=env).returncode, 0)
        result = self.run_cmd('del', 'r1', env=env)
        self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))
        self.assertEqual((self.data / 'skip_rules.txt').read_text(), '')
        self.assertEqual((self.root / 'apk-files/skip_rules.txt').read_text(), '')

    def test_real_sync_failures_leave_both_versions_unchanged(self):
        shutil.copy(SCRIPT.parent / 'skipapk.sh', self.root / 'scripts/skipapk.sh')
        ext = self.root / 'apk-files'
        env = dict(self.env, ADB_EXT=str(ext))
        result = self.run_cmd('add', 'jtj', 'one', input='pkg|one\n', env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        before = self.snapshot()
        external = (ext / 'skip_rules.txt').read_bytes()
        bindir = self.root / 'bin'
        bindir.mkdir()
        for command in ('cp', 'mv', 'chown', 'chmod'):
            wrapper = bindir / command
            real = shutil.which(command)
            wrapper.write_text(
                '#!/bin/sh\n'
                'case "$*" in *".skiprules-sync."*) exit 1;; esac\n'
                f'exec "{real}" "$@"\n')
            wrapper.chmod(0o755)
            failed_env = dict(env, PATH=str(bindir) + os.pathsep + env['PATH'])
            result = self.run_cmd('toggle', 'r1', '0', env=failed_env)
            self.assertNotEqual(result.returncode, 0, command)
            self.assertIn('sync-fail:', result.stderr, command)
            self.assertEqual(self.snapshot(), before, command)
            self.assertEqual((ext / 'skip_rules.txt').read_bytes(), external, command)
            wrapper.unlink()

    def test_sync_empty_and_nonempty_use_same_permissions(self):
        shutil.copy(SCRIPT.parent / 'skipapk.sh', self.root / 'scripts/skipapk.sh')
        ext = self.root / 'apk-files'
        env = dict(self.env, ADB_EXT=str(ext))
        result = self.run_cmd('add', 'jtj', 'one', input='pkg|one\n', env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        target = ext / 'skip_rules.txt'
        self.assertEqual(target.read_text(), 'pkg|one\n')
        self.assertEqual(target.stat().st_mode & 0o777, 0o660)
        self.assertEqual((target.stat().st_uid, target.stat().st_gid),
                         (ext.stat().st_uid, ext.stat().st_gid))
        result = self.run_cmd('del', 'r1', env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(target.read_text(), '')
        self.assertEqual(target.stat().st_mode & 0o777, 0o660)
        self.assertEqual((target.stat().st_uid, target.stat().st_gid),
                         (ext.stat().st_uid, ext.stat().st_gid))

    def test_manual_sync_preserves_runtime_rules_when_source_missing_or_target_invalid(self):
        apk = self.root / 'scripts/skipapk.sh'
        shutil.copy(SCRIPT.parent / 'skipapk.sh', apk)
        self.data.mkdir(exist_ok=True)
        ext = self.root / 'apk-files'
        ext.mkdir()
        target = ext / 'skip_rules.txt'
        target.write_text('working|rule\n')
        env = dict(self.env, ADB_EXT=str(ext))

        def sync():
            return subprocess.run(['sh', str(apk), 'sync'], env=env, text=True,
                                  capture_output=True, timeout=5)

        self.assertNotEqual(sync().returncode, 0)
        self.assertEqual(target.read_text(), 'working|rule\n')
        (self.data / 'skip_rules.txt').write_text('replacement|rule\n')
        target.unlink()
        target.mkdir()
        self.assertNotEqual(sync().returncode, 0)
        self.assertEqual(list(target.iterdir()), [])
        target.rmdir()
        foreign = self.root / 'foreign'
        foreign.write_text('other data\n')
        target.symlink_to(foreign)
        self.assertNotEqual(sync().returncode, 0)
        self.assertEqual(foreign.read_text(), 'other data\n')
        target.unlink()
        result = sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'synced')
        self.assertEqual(target.read_text(), 'replacement|rule\n')

    def test_remove_failure_preserves_version_and_checks_disable(self):
        apk = self.root / 'scripts/skipapk.sh'
        shutil.copy(SCRIPT.parent / 'skipapk.sh', apk)
        self.data.mkdir()
        version = self.data / 'skipapk.ver'
        version.write_text('8\n')
        bindir = self.root / 'bin'
        bindir.mkdir()
        pm = bindir / 'pm'
        pm.write_text('#!/bin/sh\ncase "$1" in list) echo package:io.ksuadblock.skip;; '
                      'uninstall) echo Failure; exit 1;; esac\n')
        pm.chmod(0o755)
        settings = bindir / 'settings'
        settings.write_text('#!/bin/sh\ncase "$1" in get) echo null;; esac\n')
        settings.chmod(0o755)
        env = dict(self.env, PATH=str(bindir) + os.pathsep + self.env['PATH'])
        result = subprocess.run(['sh', str(apk), 'remove'], env=env, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(version.read_text(), '8\n')
        settings.write_text('#!/bin/sh\nexit 1\n')
        result = subprocess.run(['sh', str(apk), 'remove'], env=env, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('fail:disable', result.stdout)
        self.assertEqual(version.read_text(), '8\n')

    def test_install_signature_mismatch_preserves_old_app_and_success_upgrades(self):
        apk_script = self.root / 'scripts/skipapk.sh'
        shutil.copy(SCRIPT.parent / 'skipapk.sh', apk_script)
        bundled = self.root / 'bin/skip/ksu-skip.apk'
        bundled.parent.mkdir(parents=True)
        bundled.write_bytes(b'apk')
        self.data.mkdir()
        version = self.data / 'skipapk.ver'
        version.write_text('8\n')
        bindir = self.root / 'mock-bin'
        bindir.mkdir()
        log = self.root / 'pm.log'
        pm = bindir / 'pm'
        pm.write_text('#!/bin/sh\n'
                      'echo "$*" >> "$PM_LOG"\n'
                      'case "$1" in\n'
                      '  list) echo package:io.ksuadblock.skip;;\n'
                      '  install) if [ "$PM_FAIL" = 1 ]; then '
                      'echo Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]; exit 1; '
                      'else echo Success; fi;;\n'
                      '  uninstall) echo unexpected-uninstall; exit 1;;\n'
                      'esac\n')
        pm.chmod(0o755)
        env = dict(self.env, PATH=str(bindir) + os.pathsep + self.env['PATH'],
                   PM_LOG=str(log), PM_FAIL='1')
        result = subprocess.run(['sh', str(apk_script), 'install'], env=env,
                                text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('fail:signature-incompatible', result.stdout)
        self.assertEqual(version.read_text(), '8\n')
        self.assertNotIn('uninstall', log.read_text())
        self.assertTrue((self.data / 'skipapk.install_error').exists())
        self.assertIn('signature-incompatible', (self.data / 'skipapk.errors.log').read_text())
        env['PM_FAIL'] = '0'
        result = subprocess.run(['sh', str(apk_script), 'install'], env=env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('installed', result.stdout)
        expected_version = subprocess.check_output(['sh', str(apk_script), 'apkver'], env=env, text=True)
        self.assertRegex(expected_version, r'^\d+\n$')
        self.assertEqual(version.read_text(), expected_version)
        self.assertNotIn('uninstall', log.read_text())
        self.assertFalse((self.data / 'skipapk.install_error').exists())

    def test_boot_install_failure_preserves_external_rules_and_reports_status(self):
        apk_script = self.root / 'scripts/skipapk.sh'
        shutil.copy(SCRIPT.parent / 'skipapk.sh', apk_script)
        bundled = self.root / 'bin/skip/ksu-skip.apk'
        bundled.parent.mkdir(parents=True)
        bundled.write_bytes(b'apk')
        self.data.mkdir()
        (self.data / 'skipapk.ver').write_text('8\n')
        (self.data / 'skip_rules.txt').write_text('new|rule\n')
        ext = self.root / 'external'
        ext.mkdir()
        (ext / 'skip_rules.txt').write_text('old|rule\n')
        bindir = self.root / 'mock-bin'
        bindir.mkdir()
        pm = bindir / 'pm'
        pm.write_text('#!/bin/sh\necho "$*" >> "$PM_LOG"\n'
                      'case "$1" in list) echo package:io.ksuadblock.skip;; '
                      'install) echo Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]; exit 1;; '
                      'uninstall) exit 1;; esac\n')
        pm.chmod(0o755)
        env = dict(self.env, PATH=str(bindir) + os.pathsep + self.env['PATH'],
                   ADB_EXT=str(ext), PM_LOG=str(self.root / 'pm.log'))
        service = (SCRIPT.parent.parent / 'service.sh').read_text()
        block = service.split('# 无障碍 APK 的升级挪到开机后做', 1)[1].split(
            '# ---- 常驻守护：统一入口 ----', 1)[0]
        block = block[block.index('(\n'):].replace('sleep 25', ':').replace(
            ') </dev/null >/dev/null 2>&1 &', ')')
        result = subprocess.run(['sh', '-c', 'MODDIR="$1"; DATA="$2"\n' + block,
                                 'test', str(self.root), str(self.data)],
                                env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((ext / 'skip_rules.txt').read_text(), 'old|rule\n')
        self.assertNotIn('uninstall', (self.root / 'pm.log').read_text())
        result = subprocess.run(['sh', str(apk_script), 'status'], env=env,
                                text=True, capture_output=True)
        self.assertIn('install_error=1', result.stdout)
        self.assertIn('sync_error=0', result.stdout)

    def test_sync_error_status_clears_after_success(self):
        apk_script = self.root / 'scripts/skipapk.sh'
        shutil.copy(SCRIPT.parent / 'skipapk.sh', apk_script)
        self.data.mkdir()
        (self.data / 'skip_rules.txt').write_text('pkg|rule\n')
        ext = self.root / 'external'
        ext.write_text('not a directory')
        env = dict(self.env, ADB_EXT=str(ext))
        result = subprocess.run(['sh', str(apk_script), 'sync'], env=env,
                                text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.data / 'skipapk.sync_error').exists())
        self.assertIn('sync:', (self.data / 'skipapk.errors.log').read_text())
        result = subprocess.run(['sh', str(apk_script), 'status'], env=env,
                                text=True, capture_output=True)
        self.assertIn('sync_error=1', result.stdout)
        ext.unlink()
        result = subprocess.run(['sh', str(apk_script), 'sync'], env=env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.data / 'skipapk.sync_error').exists())


if __name__ == '__main__':
    unittest.main()
