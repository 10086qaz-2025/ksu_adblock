import base64
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/pathlock.sh'
INSTALLER = SCRIPT.parent.parent / 'customize.sh'


@unittest.skipUnless(os.geteuid() == 0, 'persistence validates root ownership')
class PathlockExclusions(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        self.rules = self.mod / 'rules'
        self.rules.mkdir()
        # Rewrite all hard-coded Android paths before invoking the shadow copy.
        script = SCRIPT.read_text().replace('/data/', str(self.root / 'shadow/data') + '/')
        self.script = self.mod / 'scripts/pathlock.sh'
        self.script.write_text(script)
        self.data = self.root / 'state'
        self.persistent = self.data / 'pathlock.exclude.txt'
        self.old = self.root / 'modules/ksu_adblock'
        self.old.parent.mkdir()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.log = self.root / 'chattr.log'
        for name, body in {
            'chattr': 'printf "%s\\n" "$*" >> "$LOG"',
            'lsattr': 'printf "%s %s\\n" ---------------- "$2"',
            'toybox': 'exit 1',
        }.items():
            path = self.bin / name
            path.write_text('#!/bin/sh\n' + body + '\n')
            path.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), LOG=str(self.log),
                        PATH=str(self.bin) + os.pathsep + os.environ['PATH'])
        self.excluded = self.target('com.example.excluded', 'adcache')
        self.fragment = self.target('com.example.allowed', 'protected/adcache')
        self.allowed = self.target('com.example.allowed', 'ordinary/adcache')
        (self.rules / 'pathlock.exclude.txt').write_text(
            '# comment\ncom.example.excluded\r\n/protected/\n')
        (self.rules / 'pathlock.patterns').write_text('adcache\n')
        (self.rules / 'pathlock.apps').write_text(
            'com.example.excluded\ncom.example.allowed\n')
        (self.rules / 'pathlock.txt').write_text(
            '\n'.join(map(str, (self.excluded, self.fragment, self.allowed))) + '\n')

    def tearDown(self):
        self.tmp.cleanup()

    def target(self, pkg, rel):
        path = self.root / 'shadow/data/data' / pkg / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
        return path

    def run_cmd(self, *args, check=True):
        return subprocess.run(['sh', str(self.script), *map(str, args)], env=self.env,
                              text=True, capture_output=True, timeout=10, check=check)

    def seed(self):
        self.run_cmd('exclude-install', self.old, 'fresh')

    def legacy(self, contents):
        (self.old / 'scripts').mkdir(parents=True)
        (self.old / 'rules').mkdir()
        (self.old / 'scripts/pathlock.sh').write_text('EXCLUDE=$MODDIR/rules/pathlock.exclude.txt\n')
        config = self.old / 'rules/pathlock.exclude.txt'
        if contents is not None:
            config.write_bytes(contents)
        return config

    def install(self):
        (self.mod / 'customize.sh').write_text(
            INSTALLER.read_text().replace('/data/adb/modules/ksu_adblock', str(self.old)))
        (self.mod / 'module.prop').write_text('id=ksu_adblock\n')
        (self.mod / 'scripts/adblock.sh').write_text('exit 0\n')
        return subprocess.run(['sh', '-c', 'ui_print() { printf "%s\\n" "$*"; }; '
                               'set_perm() { :; }; set_perm_recursive() { :; }; '
                               '. "$MODPATH/customize.sh"'],
                              env=dict(self.env, MODPATH=str(self.mod)), text=True,
                              capture_output=True, timeout=10, check=True)

    def assert_exclusions(self):
        calls = self.log.read_text() if self.log.exists() else ''
        self.assertNotIn(str(self.excluded), calls)
        self.assertNotIn(str(self.fragment), calls)
        self.assertIn(str(self.allowed), calls)
        done = (self.data / 'pathlock_done.txt').read_text()
        self.assertNotIn(str(self.excluded), done)
        self.assertNotIn(str(self.fragment), done)
        self.assertIn(str(self.allowed), done)

    def test_fixed_paths_apply(self):
        self.seed()
        self.run_cmd('apply')
        self.assert_exclusions()

    def test_manual_lockapps(self):
        self.seed()
        self.run_cmd('lockapps', 'com.example.excluded', 'com.example.allowed')
        self.assert_exclusions()

    def test_default_lockapps_and_applyall(self):
        self.seed()
        for action in ('lockapps', 'applyall'):
            with self.subTest(action=action):
                self.run_cmd(action)
                self.assert_exclusions()

    def test_bootapply_obeys_exclusion(self):
        self.seed()
        (self.data / 'pathlock.enable').touch()
        self.run_cmd('bootapply')
        self.assert_exclusions()

    def test_installer_migrates_live_list_and_reinstall_preserves_user_edits(self):
        original = b'# live user settings\r\ncom.example.excluded\r\n/protected/\n'
        old_config = self.legacy(original)
        self.data.mkdir()
        (self.data / 'pathlock.enable').touch()
        (self.rules / 'pathlock.exclude.txt').write_text('different defaults\n')
        self.install()
        self.assertEqual(self.persistent.read_bytes().split(b'\n', 1)[1], original)
        self.assertEqual(old_config.read_bytes(), original)
        self.assertEqual(self.persistent.stat().st_mode & 0o777, 0o600)
        self.run_cmd('bootapply')
        self.assert_exclusions()
        edited = b'everything\n'
        self.run_cmd('exclude-save', base64.b64encode(edited).decode())
        old_config.write_text('stale module copy\n')
        self.install()
        self.assertEqual(self.run_cmd('exclude-show').stdout, edited.decode())

    def test_deliberately_empty_legacy_list_does_not_adopt_defaults(self):
        self.legacy(b'')
        self.install()
        self.assertEqual(self.run_cmd('exclude-show').stdout, '')
        self.run_cmd('apply')
        self.assertIn(str(self.excluded), self.log.read_text())
        self.assertIn(str(self.fragment), self.log.read_text())

    def test_fresh_install_seeds_only_when_no_old_data_or_module(self):
        self.install()
        self.assertEqual(self.persistent.read_bytes().split(b'\n', 1)[1],
                         (self.rules / 'pathlock.exclude.txt').read_bytes())

    def test_unavailable_migration_blocks_all_lock_entries_without_removing_enable(self):
        self.legacy(None)
        self.data.mkdir()
        marker = self.data / 'pathlock.enable'
        marker.touch()
        self.assertIn('暂不新增锁定', self.install().stdout)
        for cmd in ('apply', 'applyall', 'bootapply', 'enable', 'lockapps', 'list'):
            self.assertNotEqual(self.run_cmd(cmd, check=False).returncode, 0, cmd)
        self.assertIn('exclusions=missing', self.run_cmd('status').stdout)
        self.assertTrue(marker.exists())
        self.assertFalse(self.log.exists())
        self.run_cmd('disable')
        self.assertFalse(marker.exists())

    def test_cannot_migrate_defaults_from_new_live_module_or_same_directory(self):
        self.legacy(b'should not become the effective list\n')
        (self.old / 'scripts/pathlock.sh').write_bytes(self.script.read_bytes())
        self.assertIn('暂不新增锁定', self.install().stdout)
        self.assertFalse(self.persistent.exists())
        r = subprocess.run(['sh', str(self.old / 'scripts/pathlock.sh'), 'exclude-install', str(self.old), 'fresh'],
                           env=self.env, capture_output=True, timeout=10)
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse(self.persistent.exists())

    def test_missing_live_module_with_existing_data_stays_uninitialized(self):
        self.data.mkdir()
        self.assertIn('暂不新增锁定', self.install().stdout)
        self.assertEqual(self.run_cmd('exclude-show', check=False).returncode, 4)
        self.assertNotEqual(self.run_cmd('enable', check=False).returncode, 0)
        self.assertFalse((self.data / 'pathlock.enable').exists())

    def test_legacy_symlink_is_not_followed(self):
        config = self.legacy(None)
        target = self.root / 'external'
        target.write_bytes(b'/outside/\n')
        config.symlink_to(target)
        self.assertIn('暂不新增锁定', self.install().stdout)
        self.assertTrue(config.is_symlink())
        self.assertFalse(self.persistent.exists())
        self.assertEqual(target.read_bytes(), b'/outside/\n')

    def test_data_directory_ancestor_symlink_is_not_followed(self):
        actual, alias = self.root / 'actual', self.root / 'alias'
        actual.mkdir()
        alias.symlink_to(actual, target_is_directory=True)
        self.env['ADB_DATA'] = str(alias / 'state')
        self.assertNotEqual(self.run_cmd('exclude-setup', '', check=False).returncode, 0)
        self.assertNotEqual(self.run_cmd('exclude-show', check=False).returncode, 4)
        self.assertEqual(list(actual.iterdir()), [])

    def test_save_checks_payload_and_never_unlocks_or_relocks(self):
        self.seed()
        old = self.persistent.read_bytes()
        for bad in ('%%%', 'YQ=', 'AA=='):
            self.assertNotEqual(self.run_cmd('exclude-save', bad, check=False).returncode, 0)
            self.assertEqual(self.persistent.read_bytes(), old)
        marker = self.data / 'pathlock.enable'
        done = self.data / 'pathlock_done.txt'
        marker.touch()
        done.write_text(str(self.excluded) + '\n')
        self.assertEqual(self.run_cmd('exclude-save', '').stdout, 'saved\n')
        self.assertEqual(self.run_cmd('exclude-show').stdout, '')
        self.assertTrue(marker.exists())
        self.assertEqual(done.read_text(), str(self.excluded) + '\n')
        self.assertFalse(self.log.exists())

    def test_unknown_destination_objects_preserved(self):
        self.data.mkdir()
        outside = self.root / 'outside'
        outside.write_bytes(b'unknown\n')
        for make in (lambda: self.persistent.symlink_to(outside),
                     lambda: os.link(outside, self.persistent),
                     self.persistent.mkdir,
                     self.persistent.touch):
            with self.subTest(make=make):
                make()
                before = self.persistent.lstat()
                for action, args in (('exclude-show', ()), ('exclude-setup', ('',)),
                                     ('exclude-save', ('',)), ('exclude-install', (self.old, 'fresh')),
                                     ('apply', ())):
                    self.assertNotEqual(self.run_cmd(action, *args, check=False).returncode, 0)
                self.assertEqual(before.st_ino, self.persistent.lstat().st_ino)
                self.assertEqual(outside.read_bytes(), b'unknown\n')
                if self.persistent.is_dir():
                    self.persistent.rmdir()
                else:
                    self.persistent.unlink()

    def test_explicit_setup_is_noclobber(self):
        self.assertEqual(self.run_cmd('exclude-show', check=False).returncode, 4)
        self.assertEqual(self.run_cmd('exclude-setup', 'L3Byb3RlY3RlZC8K').stdout, 'saved\n')
        self.assertNotEqual(self.run_cmd('exclude-setup', '', check=False).returncode, 0)
        self.assertEqual(self.run_cmd('exclude-show').stdout, '/protected/\n')

    def test_failed_atomic_replacement_preserves_original(self):
        self.seed()
        before = self.persistent.read_bytes()
        (self.bin / 'mv').write_text('#!/bin/sh\nexit 1\n')
        (self.bin / 'mv').chmod(0o755)
        failure = self.run_cmd('exclude-save', '', check=False)
        self.assertNotEqual(failure.returncode, 0)
        self.assertEqual(self.persistent.read_bytes(), before)
        self.assertFalse((self.data / 'pathlock.lock').exists())


if __name__ == '__main__':
    unittest.main()
