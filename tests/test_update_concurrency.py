import os
import pathlib
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class UpdateConcurrency(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = pathlib.Path(self.tmp.name)
        self.mod = self.base / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        (self.mod / 'rules').mkdir()
        shutil.copy(ROOT / 'scripts/adblock.sh', self.mod / 'scripts/adblock.sh')
        (self.mod / 'rules/sources.default').write_text('test|1|Test|https://example.test/list\n')
        self.data = self.base / 'data'
        self.bin = self.base / 'bin'
        self.bin.mkdir()
        curl = self.bin / 'curl'
        curl.write_text('''#!/bin/sh
while [ "$1" != "-o" ] && [ $# -gt 0 ]; do shift; done
shift
out=$1
touch "$MARKER"
while [ ! -f "$RELEASE" ]; do sleep 0.05; done
if [ -f "$FAIL" ]; then exit 1; fi
i=0; while [ "$i" -lt 12 ]; do echo "domain$i.example.com"; i=$((i+1)); done > "$out"
''')
        curl.chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.environ['PATH'],
                        ADB_DATA=str(self.data), ADB_HOSTS=str(self.base / 'hosts'),
                        ADB_NO_MOUNT='1', MARKER=str(self.base / 'marker'),
                        RELEASE=str(self.base / 'release'), FAIL=str(self.base / 'fail'))
        self.script = str(self.mod / 'scripts/adblock.sh')

    def inject_candidate_publish_failure(self):
        # Fail only the staged full candidate's atomic rename, not preparation,
        # rollback backup, or a different process's successful rebuild.
        real_mv = shutil.which('mv')
        self.assertIsNotNone(real_mv)
        self.env['TEST_REAL_MV'] = real_mv
        mv = self.bin / 'mv'
        mv.write_text('''#!/bin/sh
if [ "${TEST_FAIL_CANDIDATE_PUBLISH:-0}" = 1 ] && [ "$1" = -fT ] && [ "$3" = "$ADB_DATA/hosts.full" ]; then
  case "$2" in
    "$ADB_DATA"/.build-publish.*/full)
      echo 'test: candidate publish rename failed' >&2
      exit 1 ;;
  esac
fi
exec "$TEST_REAL_MV" "$@"
''')
        mv.chmod(0o755)

    def tearDown(self):
        self.tmp.cleanup()

    def run_update(self, **extra):
        return subprocess.Popen(['sh', self.script, 'update'], env=dict(self.env, **extra),
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    def wait_marker(self):
        for _ in range(200):
            if (self.base / 'marker').exists():
                return
            time.sleep(.025)
        self.fail('update did not start downloading')

    def test_overlap_does_not_truncate_or_report_done(self):
        first = self.run_update(ADB_UPDATE_LOG='1')
        try:
            self.wait_marker()
            log = self.data / 'update.log'
            before = log.read_text()
            second = self.run_update(ADB_UPDATE_LOG='1')
            out, _ = second.communicate(timeout=10)
            self.assertNotEqual(second.returncode, 0)
            self.assertIn('UPDATE_BUSY', out)
            self.assertNotIn('DONE', out)
            self.assertEqual(log.read_text(), before)
            (self.base / 'release').touch()
            first.communicate(timeout=20)
            self.assertEqual(first.returncode, 0)
            self.assertIn('DONE', log.read_text())
            self.assertFalse((self.data / 'update.lock').exists())
        finally:
            if first.poll() is None:
                first.kill(); first.communicate()

    def test_missing_enabled_source_does_not_replace_existing_full_rules(self):
        (self.mod / 'rules/sources.default').write_text(
            'good|1|Good|https://good.test/list\n'
            'missing|1|Missing|https://bad.test/list\n')
        curl = self.bin / 'curl'
        curl.write_text('''#!/bin/sh
for arg in "$@"; do case "$arg" in https://bad.test/*) exit 1;; esac; done
while [ "$1" != "-o" ] && [ $# -gt 0 ]; do shift; done
shift; out=$1
i=0; while [ "$i" -lt 12 ]; do echo "domain$i.example.com"; i=$((i+1)); done > "$out"
''')
        self.data.mkdir()
        previous = self.data / 'hosts.full'
        previous.write_text('original rules\n')
        result = self.run_update()
        out, _ = result.communicate(timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('没有有效缓存', out)
        self.assertEqual(previous.read_text(), 'original rules\n')

    def test_source_toggle_during_download_prevents_publication(self):
        self.data.mkdir()
        previous = self.data / 'hosts.full'
        previous.write_text('original rules\n')
        proc = self.run_update()
        try:
            self.wait_marker()
            toggle = subprocess.run(['sh', self.script, 'source_set', 'test', '0'], env=self.env,
                                    capture_output=True, text=True, timeout=10)
            self.assertEqual(toggle.returncode, 0, toggle.stderr)
            (self.base / 'release').touch()
            out, _ = proc.communicate(timeout=25)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn('下载期间规则源配置已改变', out)
            self.assertEqual(previous.read_text(), 'original rules\n')
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.communicate()

    def test_uncertain_lock_is_never_removed(self):
        lock = self.data / 'update.lock'
        lock.mkdir(parents=True)
        (lock / 'pid').write_text('99999999\n')
        proc = self.run_update()
        out, _ = proc.communicate(timeout=10)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('UPDATE_BUSY', out)
        self.assertTrue(lock.exists())

    def test_termination_releases_lock_without_success(self):
        proc = self.run_update()
        try:
            self.wait_marker()
            proc.terminate()
            (self.base / 'release').touch()
            out, _ = proc.communicate(timeout=20)
            self.assertNotEqual(proc.returncode, 0)
            self.assertNotIn('\nDONE\n', out)
            self.assertFalse((self.data / 'update.lock').exists())
        finally:
            if proc.poll() is None:
                proc.kill(); proc.communicate()

    def test_build_failure_does_not_advance_timestamps(self):
        (self.base / 'release').touch()
        self.inject_candidate_publish_failure()
        self.data.mkdir()
        previous = self.data / 'hosts.full'
        previous.write_text('# ksu_adblock\n0.0.0.0 old.example.com\n')
        rev = self.data / 'build.rev'
        rev.write_text('123\n')
        (self.data / 'last_update').write_text('old\n')
        (self.data / 'last_auto_ts').write_text('123\n')
        proc = self.run_update(ADB_AUTO_UPDATE='1', TEST_FAIL_CANDIDATE_PUBLISH='1')
        out, _ = proc.communicate(timeout=20)
        self.assertNotEqual(proc.returncode, 0, out)
        self.assertIn('test: candidate publish rename failed', out)
        self.assertIn('UPDATE_FAILED', out)
        self.assertNotIn('DONE', out.splitlines())
        self.assertEqual(previous.read_text(), '# ksu_adblock\n0.0.0.0 old.example.com\n')
        self.assertEqual(rev.read_text(), '123\n')
        self.assertEqual((self.data / 'last_update').read_text(), 'old\n')
        self.assertEqual((self.data / 'last_auto_ts').read_text(), '123\n')

    def test_failed_update_preserves_concurrent_rebuild(self):
        # Pause the update immediately before build_lock. The older implementation
        # had already taken its rollback snapshot at that point.
        script = pathlib.Path(self.script)
        source = script.read_text()
        needle = '\n  build_lock || return 1\n  # Keep source switches stable'
        self.assertIn(needle, source)
        source = source.replace(needle, '''
  if [ "${TEST_BUILD_GATE:-0}" = 1 ]; then
    touch "$BUILD_ENTERED"
    while [ ! -f "$BUILD_RELEASE" ]; do sleep 0.05; done
  fi
  build_lock || return 1
  # Keep source switches stable''', 1)
        script.write_text(source)
        self.inject_candidate_publish_failure()
        self.data.mkdir()
        old_snapshot = '# ksu_adblock\n0.0.0.0 old.example.com\n'
        (self.data / 'hosts.full').write_text(old_snapshot)
        live = self.base / 'hosts'
        live.write_text('old live\n')
        (self.base / 'release').touch()
        gate = self.base / 'build-entered'
        release = self.base / 'build-release'
        proc = self.run_update(TEST_FAIL_CANDIDATE_PUBLISH='1',
                               TEST_BUILD_GATE='1', BUILD_ENTERED=str(gate),
                               BUILD_RELEASE=str(release))
        try:
            for _ in range(400):
                if gate.exists():
                    break
                if proc.poll() is not None:
                    self.fail('update exited before reaching build')
                time.sleep(.025)
            else:
                self.fail('update did not reach build')
            self.assertEqual((self.data / 'hosts.prev').read_text(), old_snapshot)
            (self.data / 'blacklist.txt').write_text('newer.example.com\n')
            rebuilt = subprocess.run(['sh', self.script, 'rebuild'], env=self.env,
                                     capture_output=True, text=True, timeout=20)
            self.assertEqual(rebuilt.returncode, 0, rebuilt.stdout + rebuilt.stderr)
            expected = (self.data / 'hosts.full').read_text()
            self.assertIn('newer.example.com', expected)
            expected_rev = (self.data / 'build.rev').read_text()
            release.touch()
            out, _ = proc.communicate(timeout=20)
            self.assertNotEqual(proc.returncode, 0, out)
            self.assertIn('test: candidate publish rename failed', out)
            self.assertIn('UPDATE_FAILED', out)
            self.assertNotIn('DONE', out.splitlines())
            self.assertEqual((self.data / 'hosts.full').read_text(), expected)
            self.assertEqual((self.data / 'build.rev').read_text(), expected_rev)
            self.assertEqual(live.read_text(), 'old live\n')
        finally:
            release.touch()
            if proc.poll() is None:
                proc.kill(); proc.communicate()

    def test_update_does_not_remount_during_suspend(self):
        script = pathlib.Path(self.script)
        source = script.read_text()
        start = source.index('mount_now() {')
        end = source.index('\n}\n\n# 重建锁', start) + 3
        script.write_text(source[:start] + 'mount_now() { touch "$ADB_DATA/mount-called"; return 1; }\n' + source[end:])
        self.data.mkdir()
        (self.data / 'suspended').touch()
        (self.data / 'paused').touch()
        live = self.base / 'hosts'
        live.write_text('127.0.0.1 localhost\n')
        live_inode = live.stat().st_ino
        (self.base / 'release').touch()
        proc = self.run_update(ADB_NO_MOUNT='0')
        out, _ = proc.communicate(timeout=30)
        self.assertEqual(proc.returncode, 0, out)
        self.assertIn('apply-deferred', out.splitlines())
        self.assertIn('DONE', out.splitlines())
        self.assertIn('0.0.0.0 domain0.example.com', (self.data / 'hosts.full').read_text())
        self.assertEqual(live.read_text(), '127.0.0.1 localhost\n')
        self.assertEqual(live.stat().st_ino, live_inode)
        self.assertFalse((self.data / 'mount-called').exists())
        self.assertTrue((self.data / 'suspended').exists())
        self.assertTrue((self.data / 'paused').exists())


if __name__ == '__main__':
    unittest.main()
