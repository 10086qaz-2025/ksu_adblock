import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PKG = 'com.example.app'


class SkipRoutineRaces(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.data = self.root / 'state'
        self.data.mkdir()
        scripts = self.root / 'module/scripts'
        scripts.mkdir(parents=True)
        (scripts / 'skip.sh').write_text((ROOT / 'scripts/skip.sh').read_text().replace('/data/', str(self.root) + '/data/'))
        shutil.copy(ROOT / 'scripts/powerlib.sh', scripts / 'powerlib.sh')
        (scripts / 'stats.sh').write_text('printf "stat\\n" >> "$CALLS"\n')
        # Keep the script name in cmdline, matching the production check.
        (scripts / 'fgwatch.sh').write_text('sleep 30\n')
        self.watcher = subprocess.Popen(['sh', str(scripts / 'fgwatch.sh')], start_new_session=True)
        (self.data / 'fgwatch.pid').write_text(str(self.watcher.pid) + '\n')
        (self.data / 'foreground.pkg').write_text(PKG + '\n')
        (self.data / 'skip_apps.txt').write_text(PKG + '\ncom.other.app\n')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.xml = self.root / 'fixture.xml'
        self.xml.write_text('<hierarchy><node package="com.example.app" bounds="[0,0][1000,2000]">'
                            '<node package="com.example.app" bounds="[800,20][980,120]" '
                            'text="跳过广告" content-desc="" resource-id="" clickable="true" enabled="true"/>'
                            '</node></hierarchy>')
        self.fake('uiautomator', '''
printf '%s\n' "$2" >> "$PATHS"
cp "$FIXTURE" "$2"
case "$MODE" in
  deselect) printf 'com.other.app\\n' > "$ADB_DATA/skip_apps.txt" ;;
  switch) printf 'com.other.app\\n' > "$ADB_DATA/foreground.pkg" ;;
  disabled|suspended|paused|skip_feature.off) : > "$ADB_DATA/$MODE" ;;
  concurrent) sleep 1 ;;
esac
''')
        self.fake('input', 'printf "input\\n" >> "$CALLS"; [ "$MODE" != fail ]\n')
        self.env = dict(os.environ, ADB_DATA=str(self.data), FIXTURE=str(self.xml),
                        PATHS=str(self.root / 'paths'), CALLS=str(self.root / 'calls'),
                        PATH=str(self.bin) + os.pathsep + os.environ['PATH'])
        self.script = str(scripts / 'skip.sh')

    def fake(self, name, body):
        p = self.bin / name
        p.write_text('#!/bin/sh\n' + body)
        p.chmod(0o755)

    def tearDown(self):
        import signal
        os.killpg(self.watcher.pid, signal.SIGTERM)
        self.watcher.wait(timeout=5)
        self.tmp.cleanup()

    def run_routine(self, mode):
        return subprocess.run(['sh', self.script, 'routine', PKG], env=dict(self.env, MODE=mode),
                              text=True, capture_output=True, timeout=15)

    def calls(self):
        p = self.root / 'calls'
        return p.read_text() if p.exists() else ''

    def test_state_changes_during_dump_cancel_touch(self):
        for mode in ('deselect', 'switch', 'disabled', 'suspended'):
            with self.subTest(mode=mode):
                (self.data / 'skip_apps.txt').write_text(PKG + '\ncom.other.app\n')
                (self.data / 'foreground.pkg').write_text(PKG + '\n')
                for marker in ('disabled', 'suspended', 'paused'):
                    (self.data / marker).unlink(missing_ok=True)
                self.assertEqual(self.run_routine(mode).returncode, 0)
                self.assertEqual(self.calls(), '')

    def test_app_exclusion_pause_does_not_disable_skip(self):
        result = self.run_routine('paused')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.calls(), 'input\nstat\n')

    def test_independent_mode_ignores_hosts_markers(self):
        (self.data / 'skip_independent').touch()
        for mode in ('disabled', 'suspended'):
            with self.subTest(mode=mode):
                (self.root / 'calls').unlink(missing_ok=True)
                self.assertEqual(self.run_routine(mode).returncode, 0)
                self.assertEqual(self.calls(), 'input\nstat\n')

    def test_independent_off_cancels_touch_during_dump(self):
        (self.data / 'skip_independent').touch()
        self.assertEqual(self.run_routine('skip_feature.off').returncode, 0)
        self.assertEqual(self.calls(), '')

    def test_independent_off_blocks_before_dump(self):
        (self.data / 'skip_independent').touch()
        (self.data / 'skip_feature.off').touch()
        self.assertEqual(self.run_routine('normal').returncode, 0)
        self.assertEqual(self.calls(), '')
        self.assertFalse((self.root / 'paths').exists())

    def test_interrupted_migration_off_before_independent_blocks(self):
        (self.data / 'skip_feature.off').touch()
        self.assertEqual(self.run_routine('normal').returncode, 0)
        self.assertEqual(self.calls(), '')

    def test_malformed_markers_fail_closed(self):
        for marker in ('skip_feature.off', 'skip_independent'):
            for kind in ('directory', 'dangling', 'nonempty', 'symlink'):
                with self.subTest(marker=marker, kind=kind):
                    p = self.data / marker
                    if kind == 'directory':
                        p.mkdir()
                    elif kind == 'dangling':
                        p.symlink_to(self.root / 'missing')
                    elif kind == 'nonempty':
                        p.write_text('unexpected')
                    else:
                        target = self.root / 'target'
                        target.touch()
                        p.symlink_to(target)
                    self.assertEqual(self.run_routine('normal').returncode, 0)
                    self.assertEqual(self.calls(), '')
                    if p.is_dir() and not p.is_symlink():
                        p.rmdir()
                    else:
                        p.unlink()

    def test_failed_input_does_not_record_success(self):
        result = self.run_routine('fail')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), 'input\n')
        self.assertNotIn('已跳过', (self.data / 'skip.log').read_text())

    def test_concurrent_routines_use_unique_xml_and_clean_up(self):
        env = dict(self.env, MODE='concurrent')
        ps = [subprocess.Popen(['sh', self.script, 'routine', PKG], env=env,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
        for p in ps:
            _, err = p.communicate(timeout=15)
            self.assertEqual(p.returncode, 0, err)
        paths = (self.root / 'paths').read_text().splitlines()
        self.assertEqual(len(paths), 2)
        self.assertEqual(len(set(paths)), 2)
        self.assertTrue(all(not Path(p).exists() for p in paths))
        self.assertEqual(self.calls().count('input\n'), 2)


if __name__ == '__main__':
    unittest.main()
