import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ImportSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='module-import-test-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'scripts').mkdir()
        (self.root / 'module.prop').write_text('id=ksu_adblock\n')
        source = (ROOT / 'scripts/import.sh').read_text()
        source = source.replace('/data/adb/', str(self.root / 'shadow-adb') + '/')
        self.script = self.root / 'scripts/import.sh'
        self.script.write_text(source)
        self.data = self.root / 'data'
        (self.data / 'local').mkdir(parents=True)
        self.output = self.data / 'local/imported.txt'
        self.output.write_text('old.example\n')
        self.mods = self.root / 'mods'
        self.mods.mkdir()
        self.env = dict(os.environ, ADB_DATA=str(self.data), MODULES_DIR=str(self.mods))

    def run_import(self, mode):
        return subprocess.run(['sh', str(self.script), mode], env=self.env,
                              capture_output=True, text=True)

    def source(self, count):
        module = self.mods / 'other'
        module.mkdir()
        (module / 'module.prop').write_text('id=other\nname=Other\n')
        (module / 'hosts').write_text(''.join(f'a{i}.example\n' for i in range(count)))

    def test_empty_preserves_old(self):
        r = self.run_import('apply')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.output.read_text(), 'old.example\n')

    def test_oversize_preserves_old(self):
        self.source(200001)
        r = self.run_import('apply')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.output.read_text(), 'old.example\n')

    def test_success_and_clear(self):
        self.source(10)
        r = self.run_import('apply')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, 'imported=10\n')
        self.assertNotIn('old.example', self.output.read_text())
        r = self.run_import('clear')
        self.assertEqual(r.returncode, 0)
        self.assertFalse(self.output.exists())

    def test_clear_failure(self):
        self.output.unlink()
        self.output.mkdir()
        r = self.run_import('clear')
        self.assertNotEqual(r.returncode, 0)
        self.assertNotIn('cleared', r.stdout)
        self.assertTrue(self.output.is_dir())

    def test_sort_failure_preserves_old(self):
        self.source(10)
        bindir = self.root / 'bin'
        bindir.mkdir()
        # 扫描时允许排序，最终文件排序时注入失败。
        stub = bindir / 'sort'
        stub.write_text('#!/bin/sh\ncase "$2" in */.import-raw.*) exit 1;; esac\nexec /usr/bin/sort "$@"\n')
        stub.chmod(0o755)
        self.env['PATH'] = str(bindir) + os.pathsep + self.env['PATH']
        r = self.run_import('apply')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.output.read_text(), 'old.example\n')

    def test_partial_scan_failure_preserves_old(self):
        self.source(10)
        other = self.mods / 'second'
        other.mkdir()
        (other / 'hosts').write_text(''.join(f'b{i}.example\n' for i in range(10)))
        bindir = self.root / 'bin'
        bindir.mkdir()
        stub = bindir / 'awk'
        stub.write_text('#!/bin/sh\nif [ -e "$COUNT_FILE" ]; then exit 1; fi\n: > "$COUNT_FILE"\nexec /usr/bin/awk "$@"\n')
        stub.chmod(0o755)
        self.env['COUNT_FILE'] = str(self.root / 'count')
        self.env['PATH'] = str(bindir) + os.pathsep + self.env['PATH']
        r = self.run_import('apply')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.output.read_text(), 'old.example\n')

    def test_status_reports_scan_failure_as_unknown(self):
        self.source(10)
        bindir = self.root / 'bin'
        bindir.mkdir()
        stub = bindir / 'awk'
        stub.write_text('#!/bin/sh\nexit 1\n')
        stub.chmod(0o755)
        self.env['PATH'] = str(bindir) + os.pathsep + self.env['PATH']
        r = self.run_import('status')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('imported=1\n', r.stdout)
        self.assertIn('sources=unknown\n', r.stdout)

    def test_source_disappearing_after_scan_preserves_old_import(self):
        self.source(10)
        second = self.mods / 'other' / 'system/etc/hosts'
        second.parent.mkdir(parents=True)
        second.write_text(''.join(f'b{i}.example\n' for i in range(10)))
        source = self.script.read_text()
        line = "  scan > \"$_list\" || { echo '扫描来源失败' >&2; exit 1; }\n"
        self.assertIn(line, source)
        self.script.write_text(source.replace(line, line + '  rm -f "$TEST_REMOVE"\n', 1))
        self.env['TEST_REMOVE'] = str(second)
        r = self.run_import('apply')
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('扫描后发生变化', r.stderr)
        self.assertEqual(self.output.read_text(), 'old.example\n')

    def test_xguard_runtime_and_module_sources_are_independent(self):
        module = self.mods / 'xguard'
        module.mkdir()
        (module / 'module.prop').write_text('id=xguard\nname=XGuard\n')
        (module / 'hosts').write_text(''.join(f'm{i}.example\n' for i in range(10)))
        runtime = self.root / 'shadow-adb/xguard/shield/hosts'
        runtime.parent.mkdir(parents=True)
        runtime.write_text(''.join(f'r{i}.example\n' for i in range(10)))
        r = self.run_import('apply')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, 'imported=20\n')
        self.assertIn('m1.example', self.output.read_text())
        self.assertIn('r1.example', self.output.read_text())

    def test_uninstalled_xguard_residue_is_not_listed(self):
        # XGuard 已卸载时，残留的 /data/adb/xguard/shield/hosts 不再列为来源，
        # 避免「每次查找都有残留、删不掉」的误解。
        runtime = self.root / 'shadow-adb/xguard/shield/hosts'
        runtime.parent.mkdir(parents=True)
        runtime.write_text(''.join(f'r{i}.example\n' for i in range(10)))
        r = self.run_import('scan')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn('xguard:runtime', r.stdout)


if __name__ == '__main__':
    unittest.main()
