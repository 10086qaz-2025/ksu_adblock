#!/usr/bin/env python3
"""Isolated tests: mock Android commands and redirect all data paths."""
import os, pathlib, subprocess, tempfile, unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'scripts/skipapk.sh'

class ToggleTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = pathlib.Path(self.tmp.name)
        (self.d / 'bin').mkdir()
        (self.d / 'data').mkdir()
        text = SCRIPT.read_text()
        for prefix in ('/data', '/system', '/sdcard', '/storage', '/proc'):
            text = text.replace(prefix, str(self.d / ('shadow-' + prefix[1:])))
        self.script = self.d / 'skipapk.sh'
        self.script.write_text(text)
        settings = self.d / 'bin/settings'
        settings.write_text('''#!/bin/sh
[ "$FAIL" != "$1:$3" ] || exit 1
case "$1:$3" in
 get:enabled_accessibility_services) [ ! -f "$MOCK/list" ] || cat "$MOCK/list" ;;
 get:accessibility_enabled) if [ -f "$MOCK/flag" ]; then cat "$MOCK/flag"; else echo null; fi ;;
 put:enabled_accessibility_services) [ "$IGNORE_WRITE" = 1 ] || printf %s "$4" > "$MOCK/list" ;;
 put:accessibility_enabled) printf %s "$4" > "$MOCK/flag" ;;
 delete:enabled_accessibility_services) : > "$MOCK/list" ;;
 *) exit 2 ;;
esac
''')
        settings.chmod(0o755)
        pm = self.d / 'bin/pm'
        pm.write_text('#!/bin/sh\nprintf "package:io.ksuadblock.skip\\n"\n')
        pm.chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.d / 'bin') + ':' + os.environ['PATH'], MOCK=str(self.d), ADB_DATA=str(self.d / 'data'), ADB_EXT=str(self.d / 'ext'))
    def tearDown(self): self.tmp.cleanup()
    def run_cmd(self, action):
        return subprocess.run(['sh', str(self.script), action], env=self.env, text=True, capture_output=True)
    def put(self, value): (self.d / 'list').write_text(value)
    def get(self): return (self.d / 'list').read_text()
    def test_roundtrip_preserves_others(self):
        old = 'one.pkg/.Service:other.pkg/other.pkg.Test'
        self.put(old)
        self.assertEqual(self.run_cmd('enable').returncode, 0)
        self.assertEqual(self.get(), old + ':io.ksuadblock.skip/io.ksuadblock.skip.SkipService')
        self.assertEqual(self.run_cmd('disable').returncode, 0)
        self.assertEqual(self.get(), old)
    def test_short_and_duplicates(self):
        self.put('one/.A:io.ksuadblock.skip/.SkipService:one/.A')
        self.assertEqual(self.run_cmd('enable').returncode, 0)
        self.assertEqual(self.get(), 'one/.A:io.ksuadblock.skip/.SkipService:one/.A')
        self.assertEqual(self.run_cmd('disable').returncode, 0)
        self.assertEqual(self.get(), 'one/.A:one/.A')
    def test_read_failure_and_invalid_do_not_write(self):
        self.put('one/.A')
        self.env['FAIL'] = 'get:enabled_accessibility_services'
        self.assertNotEqual(self.run_cmd('enable').returncode, 0)
        self.assertEqual(self.get(), 'one/.A')
        self.env.pop('FAIL')
        self.put('one/.A::broken')
        self.assertNotEqual(self.run_cmd('disable').returncode, 0)
        self.assertEqual(self.get(), 'one/.A::broken')
    def test_write_failure(self):
        self.put('null')
        self.env['FAIL'] = 'put:enabled_accessibility_services'
        self.assertNotEqual(self.run_cmd('enable').returncode, 0)
        self.assertEqual(self.get(), 'null')
    def test_successful_write_without_change_is_detected(self):
        self.put('one/.A')
        self.env['IGNORE_WRITE'] = '1'
        self.assertNotEqual(self.run_cmd('enable').returncode, 0)
        self.assertEqual(self.get(), 'one/.A')
    def test_flag_failure_does_not_rollback_list(self):
        self.put('one/.A')
        self.env['FAIL'] = 'put:accessibility_enabled'
        self.assertNotEqual(self.run_cmd('enable').returncode, 0)
        self.assertEqual(self.get(), 'one/.A:io.ksuadblock.skip/io.ksuadblock.skip.SkipService')
    def test_empty_disable(self):
        self.put('io.ksuadblock.skip/.SkipService')
        self.assertEqual(self.run_cmd('disable').returncode, 0)
        self.assertEqual(self.get(), '')

if __name__ == '__main__': unittest.main()
