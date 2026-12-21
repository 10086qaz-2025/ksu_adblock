import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class LearnScanBatch(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.data = self.root / 'state'
        self.data.mkdir()
        self.module = self.root / 'module'
        scripts = self.module / 'scripts'
        scripts.mkdir(parents=True)
        self.script = scripts / 'learn.sh'
        text = (ROOT / 'scripts/learn.sh').read_text().replace('/data/adb', str(self.root / 'fake-adb'))
        self.script.write_text(text)
        shutil.copyfile(ROOT / 'scripts/powerlib.sh', scripts / 'powerlib.sh')
        (scripts / 'adblock.sh').write_text('echo rebuild >> "$ADB_DATA/calls"\nexit 1\n')
        self.apps = self.root / 'apps'
        (self.apps / 'com.example').mkdir(parents=True)
        (self.apps / 'com.example/sample').write_text('ads.example.com\n')
        hosts = self.root / 'hosts'
        hosts.write_text('127.0.0.1 localhost\n')
        self.mon = self.data / 'monitor_apps.txt'
        self.mon.write_text('com.example\n')
        self.env = dict(os.environ, ADB_DATA=str(self.data), APP_ROOT=str(self.apps),
                        ADB_HOSTS=str(hosts), TEST_APK=str(self.root / 'no-apk'))

    def scan(self):
        return subprocess.run(['sh', str(self.script), 'scanall'], env=self.env,
                              capture_output=True, text=True, timeout=15)

    def test_auto_toggle_rejects_invalid_values_and_symlink(self):
        def toggle(*args):
            return subprocess.run(['sh', str(self.script), 'auto', *args], env=self.env,
                                  capture_output=True, text=True, timeout=15)
        marker = self.data / 'auto_learn_on'
        self.assertEqual(toggle('1').returncode, 0)
        self.assertTrue(marker.is_file())
        self.assertNotEqual(toggle('invalid').returncode, 0)
        self.assertTrue(marker.is_file())
        self.assertEqual(toggle('0').returncode, 0)
        target = self.root / 'protected'
        target.write_text('untouched')
        marker.symlink_to(target)
        status = subprocess.run(['sh', str(self.script), 'status'], env=self.env,
                                capture_output=True, text=True, timeout=15)
        self.assertIn('auto=unknown\n', status.stdout)
        for value in ('0', '1'):
            self.assertNotEqual(toggle(value).returncode, 0)
            self.assertTrue(marker.is_symlink())
            self.assertEqual(target.read_text(), 'untouched')

    def test_scan_publishes_candidate_and_only_own_result(self):
        (self.data / 'learn.log').write_text('DONE\n')
        result = self.scan()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('ads.example.com|s', (self.data / 'scan/com.example.txt').read_text())
        self.assertTrue((self.data / 'last_scan').exists())
        self.assertEqual((self.data / 'learn.log').read_text(), 'DONE\n')

    @unittest.skipUnless(shutil.which('mksh'), 'Android-style mksh not installed')
    def test_mksh_scan_result_keeps_literal_pipe_delimiter(self):
        result = subprocess.run(['mksh', str(self.script), 'scanall'], env=self.env,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('候选 1 个，新增学习 0 个', result.stdout)
        self.assertTrue((self.data / 'last_scan').is_file())

    def test_failed_rebuild_retains_learned_rules_without_claiming_success(self):
        (self.data / 'auto_learn_on').touch()
        result = self.scan()
        self.assertEqual(result.returncode, 4, result.stdout + result.stderr)
        self.assertIn('未完成', result.stdout)
        self.assertEqual((self.data / 'learned.txt').read_text(), 'ads.example.com\n')
        self.assertFalse((self.data / 'last_scan').exists())

    def test_bad_selection_writes_no_candidates(self):
        self.mon.write_text('com.example\n../../outside\n')
        result = self.scan()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.data / 'scan/com.example.txt').exists())

    def test_existing_scan_lock_is_not_removed_or_reentered(self):
        boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        lock = self.data / ('.learn-scan.' + boot)
        lock.mkdir()
        (lock / 'keep').write_text('unknown')
        result = self.scan()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertEqual((lock / 'keep').read_text(), 'unknown')
        self.assertFalse((self.data / 'scan/com.example.txt').exists())

    def test_unlearn_matches_literal_domain_and_reports_rebuild_failure(self):
        file = self.data / 'learned.txt'
        file.write_text('a.b.example.com\naXb.example.com\n')
        result = subprocess.run(['sh', str(self.script), 'unlearn', 'a.b.example.com'],
                                env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 4, result.stdout + result.stderr)
        self.assertIn('apply-unconfirmed=1', result.stdout)
        self.assertEqual(file.read_text(), 'aXb.example.com\n')
