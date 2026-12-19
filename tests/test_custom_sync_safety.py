import base64
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'


class CustomSyncSafety(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        (self.data / 'lists').mkdir()
        self.script = self.root / 'mod/scripts/adblock.sh'
        self.script.parent.mkdir(parents=True)
        # Replace every Android absolute path, including /system_ext.
        text = SOURCE.read_text().replace('/data', str(self.root / 'shadow-data'))
        text = text.replace('/system', str(self.root / 'shadow-system'))
        self.script.write_text(text)
        self.conf = self.data / 'sources.conf'
        self.conf.write_text('builtin|1|Builtin|https://example.org/builtin\n')
        self.manifest = self.data / 'custom_sources.txt'
        self.env = dict(os.environ, ADB_DATA=str(self.data), ADB_HOSTS=str(self.root / 'hosts'))
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.env['PATH'] = str(self.bin) + os.pathsep + self.env['PATH']

    def run_script(self, *args, env=None):
        return subprocess.run(['sh', str(self.script), *args], env=env or self.env,
                              text=True, capture_output=True, timeout=40)

    @staticmethod
    def arg(value):
        return base64.b64encode(value.encode()).decode()

    def inject(self, command, condition):
        path = self.bin / command
        path.write_text('#!/bin/sh\n' + condition + '\nexec /usr/bin/' + command + ' "$@"\n')
        path.chmod(0o755)

    def test_normal_add_delete_and_empty(self):
        url = 'https://example.org/list'
        add = self.run_script('custom_add', self.arg('name|' + url))
        self.assertEqual(add.returncode, 0, add.stderr)
        self.assertIn('status=added', add.stdout)
        ident = next(x[3:] for x in add.stdout.splitlines() if x.startswith('id='))
        cache = self.data / 'lists' / (ident + '.txt')
        cache.write_text('cache')
        delete = self.run_script('custom_del', self.arg(url))
        self.assertEqual(delete.returncode, 0, delete.stderr)
        self.assertIn('status=deleted', delete.stdout)
        self.assertEqual(self.manifest.read_text(), '')
        self.assertFalse(cache.exists())

    def test_failures_preserve_cache_and_conf(self):
        self.manifest.write_text('name|https://example.org/list\n')
        cache = self.data / 'lists/custom_old.txt'
        cache.write_text('important')
        before = self.conf.read_text()
        for command, condition in [('tr', 'exit 1'), ('sed', 'exit 1'),
                                   ('mv', 'case "$*" in *sources.conf.sync*) exit 1;; esac')]:
            with self.subTest(command=command):
                self.inject(command, condition)
                result = self.run_script('custom')
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(cache.read_text(), 'important')
                self.assertEqual(self.conf.read_text(), before)
                (self.bin / command).unlink()

    def test_invalid_and_no_hit_do_not_rewrite(self):
        raw = '  name | https://example.org/list  \n\n'
        self.manifest.write_text(raw)
        for arg in ('!!!!', self.arg('https://no-such.example/')):
            result = self.run_script('custom_del', arg)
            self.assertNotIn('status=deleted', result.stdout)
            self.assertEqual(self.manifest.read_text(), raw)

    def test_delete_replace_failure(self):
        self.manifest.write_text('name|https://example.org/list\n')
        self.assertEqual(self.run_script('custom').returncode, 0)
        before = self.manifest.read_text()
        self.inject('mv', 'case "$*" in *.csdel.*.keep*) exit 1;; esac')
        result = self.run_script('custom_del', self.arg('https://example.org/list'))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.manifest.read_text(), before)

    def test_delete_sync_failure_restores_manifest_and_cache(self):
        url = 'https://example.org/list'
        self.manifest.write_text('name|' + url + '\n')
        self.assertEqual(self.run_script('custom').returncode, 0)
        ident = next(x.split('|')[0] for x in self.conf.read_text().splitlines()
                     if x.startswith('custom_'))
        cache = self.data / 'lists' / (ident + '.txt')
        cache.write_text('important')
        before = self.conf.read_text()
        self.inject('mv', 'case "$*" in *sources.conf.sync*) exit 1;; esac')
        result = self.run_script('custom_del', self.arg(url))
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('status=deleted', result.stdout)
        self.assertEqual(self.manifest.read_text(), 'name|' + url + '\n')
        self.assertEqual(self.conf.read_text(), before)
        self.assertEqual(cache.read_text(), 'important')

    def test_concurrent_adds(self):
        procs = [subprocess.Popen(['sh', str(self.script), 'custom_add',
                                   self.arg('n%d|https://example.org/%d' % (i, i))],
                                  env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                 for i in range(4)]
        for proc in procs:
            out, err = proc.communicate(timeout=40)
            self.assertEqual(proc.returncode, 0, err)
            self.assertIn('status=added', out)
        self.assertEqual(len(self.manifest.read_text().splitlines()), 4)
        self.assertEqual(self.conf.read_text().count('custom_'), 4)

    def test_missing_manifest_does_not_delete_config_or_cache(self):
        original = self.conf.read_text() + 'custom_old|1|Old|https://old.example/list\n'
        self.conf.write_text(original)
        cache = self.data / 'lists/custom_old.txt'
        cache.write_text('important')
        result = self.run_script('custom')
        self.assertEqual(result.returncode, 0)
        self.assertIn('清单缺失', result.stderr)
        self.assertEqual(self.conf.read_text(), original)
        self.assertEqual(cache.read_text(), 'important')
        result = self.run_script('custom_add', self.arg('new|https://new.example/list'))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.conf.read_text(), original)
        self.assertEqual(cache.read_text(), 'important')

    def test_unknown_orphan_cache_is_not_deleted(self):
        self.manifest.write_text('')
        orphan = self.data / 'lists/custom_unknown.txt'
        orphan.write_text('retain')
        result = self.run_script('custom')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(orphan.read_text(), 'retain')

    def test_legacy_cache_migrates_only_for_matching_url(self):
        url = 'https://example.org/list'
        self.manifest.write_text('name|' + url + '\n')
        cache = self.data / 'lists/custom_1.txt'
        cache.write_text('legacy')
        legacy_date = self.data / 'lists/.custom_1.date'; legacy_date.write_text('2026-12-18\n')
        self.conf.write_text(self.conf.read_text() + 'custom_1|1|Old|https://other.example/list\n')
        result = self.run_script('custom')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(cache.read_text(), 'legacy')
        self.conf.write_text('builtin|1|Builtin|https://example.org/builtin\ncustom_1|1|Old|' + url + '\n')
        result = self.run_script('custom')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(cache.read_text(), 'legacy')
        ident = next(x.split('|')[0] for x in self.conf.read_text().splitlines() if x.startswith('custom_'))
        self.assertEqual((self.data / 'lists' / (ident + '.txt')).read_text(), 'legacy')
        self.assertEqual((self.data / 'lists' / ('.' + ident + '.date')).read_text(), '2026-12-18\n')
        self.assertEqual(legacy_date.read_text(), '2026-12-18\n')

    def test_legacy_migration_uses_url_not_current_position(self):
        url = 'https://example.org/second'
        self.manifest.write_text('second|' + url + '\n')
        self.conf.write_text(self.conf.read_text() + 'custom_1|1|First|https://example.org/first\ncustom_2|1|Second|' + url + '\n')
        old = self.data / 'lists/custom_2.txt'; old.write_text('second rules')
        result = self.run_script('custom')
        self.assertEqual(result.returncode, 0, result.stderr)
        ident = next(x.split('|')[0] for x in self.conf.read_text().splitlines() if x.startswith('custom_'))
        self.assertEqual((self.data / 'lists' / (ident + '.txt')).read_text(), 'second rules')
        self.assertEqual(old.read_text(), 'second rules')

    def test_failed_legacy_copy_keeps_old_config_and_cache(self):
        url = 'https://example.org/list'
        self.manifest.write_text('name|' + url + '\n')
        original = self.conf.read_text() + 'custom_1|1|Name|' + url + '\n'
        self.conf.write_text(original)
        old = self.data / 'lists/custom_1.txt'; old.write_text('legacy')
        self.inject('cp', 'case "$*" in *custom_1.txt*) exit 1;; esac')
        result = self.run_script('custom')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.conf.read_text(), original)
        self.assertEqual(old.read_text(), 'legacy')

    def test_delete_keeps_manifest_private(self):
        url = 'https://example.org/list'
        self.manifest.write_text('name|' + url + '\nother|https://other.example/list\n')
        self.manifest.chmod(0o600)
        result = self.run_script('custom_del', self.arg(url))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.manifest.stat().st_mode & 0o777, 0o600)


if __name__ == '__main__':
    unittest.main()
