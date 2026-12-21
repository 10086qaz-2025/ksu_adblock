import os
import pathlib
import subprocess
import tempfile
import unittest

SOURCE = pathlib.Path(__file__).resolve().parents[1] / "scripts/splash.sh"

class SplashSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.mod = self.root / "mod"
        (self.mod / "scripts").mkdir(parents=True)
        (self.mod / "rules").mkdir()
        self.data = self.root / "state"
        self.apps = self.root / "apps"
        self.apps.mkdir()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.pkg = "com.example.app"
        self.app = self.apps / self.pkg
        self.app.mkdir()
        self.script = self.mod / "scripts/splash.sh"
        text = SOURCE.read_text().replace('/data/data/$1', str(self.apps) + '/$1')
        self.script.write_text(text)
        self.rules = self.mod / "rules/splash.rules"
        self.rules.write_text(self.pkg + " cache\n")
        self.env = dict(os.environ, ADB_DATA=str(self.data), PATH=str(self.bin) + ':' + os.environ['PATH'], MOCK_STATE=str(self.root / 'attrs'))
        self.mock('chattr', r"""#!/bin/sh
[ "$FAIL_CHATTR" != 1 ] || exit 1
case "$1" in
+i) printf '%s\n' "$2" >> "$MOCK_STATE" ;;
-i) [ "$FAIL_UNLOCK" != 1 ] || exit 1; touch "$MOCK_STATE"; awk -v p="$2" '$0!=p' "$MOCK_STATE" > "$MOCK_STATE.tmp"; mv "$MOCK_STATE.tmp" "$MOCK_STATE" ;;
esac
""")
        self.mock('lsattr', r"""#!/bin/sh
[ "$FAIL_LSATTR" != 1 ] || exit 1
shift
for p do
  [ -e "$p" ] || exit 1
  if [ -f "$MOCK_STATE" ] && grep -qxF "$p" "$MOCK_STATE"; then echo '----i-------- '"$p"; else echo '------------- '"$p"; fi
done
""")
        self.mock('toybox', '#!/bin/sh\nexit 1\n')
    def tearDown(self): self.tmp.cleanup()
    def mock(self, name, text):
        p = self.bin / name
        p.write_text(text)
        p.chmod(0o755)
    def run_cmd(self, *args, **extra):
        return subprocess.run(['sh', str(self.script), *args], env={**self.env, **extra}, capture_output=True, text=True)
    def test_status_preserves_preexisting_probe_file(self):
        self.data.mkdir()
        old = self.data / '.chattr_probe'
        old.write_text('keep user data')
        result = self.run_cmd('status')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(old.read_text(), 'keep user data')
        self.assertEqual(list(self.data.glob('.chattr-probe.*')), [])

    def test_status_preserves_legacy_probe_symlink(self):
        self.data.mkdir()
        target = self.root / 'unrelated'
        target.write_text('keep user data')
        old = self.data / '.chattr_probe'
        old.symlink_to(target)
        result = self.run_cmd('status')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(old.is_symlink())
        self.assertEqual(target.read_text(), 'keep user data')

    def test_status_rejects_symlinked_state_without_touching_target(self):
        self.data.mkdir()
        target = self.root / 'unrelated'
        target.write_text('keep user data')
        (self.data / 'splash_user.rules').symlink_to(target)
        before = target.stat().st_mtime_ns
        result = self.run_cmd('status')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(target.read_text(), 'keep user data')
        self.assertEqual(target.stat().st_mtime_ns, before)

    def test_probe_retained_if_unlock_fails(self):
        result = self.run_cmd('status', FAIL_UNLOCK='1')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('chattr=0', result.stdout)
        self.assertEqual(len(list(self.data.glob('.chattr-probe.*/probe'))), 1)
    def test_success_and_unrelated_immutable(self):
        other = self.app / 'other'; other.write_text('keep')
        (self.root / 'attrs').write_text(str(other) + '\n')
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        self.assertEqual(self.run_cmd('unlockall').returncode, 0)
        self.assertEqual(other.read_text(), 'keep')
        self.assertIn(str(other), (self.root / 'attrs').read_text())
    def test_nonempty_never_modified(self):
        target = self.app / 'cache'; target.mkdir(); (target / '.hidden').write_text('valuable')
        self.assertNotEqual(self.run_cmd('apply').returncode, 0)
        self.assertEqual((target / '.hidden').read_text(), 'valuable')
    def test_nonempty_file_never_modified(self):
        target = self.app / 'cache'; target.write_text('valuable')
        self.assertNotEqual(self.run_cmd('apply').returncode, 0)
        self.assertEqual(target.read_text(), 'valuable')
    def test_failed_unlock_keeps_record(self):
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        self.assertNotEqual(self.run_cmd('unlockall', FAIL_UNLOCK='1').returncode, 0)
        self.assertIn(self.pkg, (self.data / 'splash_locked.list').read_text())
    def test_weak_and_legacy(self):
        self.assertEqual(self.run_cmd('apply', FAIL_CHATTR='1').returncode, 0)
        self.assertEqual(self.run_cmd('unlockall').returncode, 0)
        target = self.app / 'cache'; target.write_text(''); target.chmod(0o400)
        (self.data / 'splash_locked.list').write_text(self.pkg + ' cache\n')
        self.assertNotEqual(self.run_cmd('unlockall').returncode, 0)
        self.assertTrue(target.exists())
    def test_legacy_immutable_and_symlink(self):
        target = self.app / 'cache'; target.mkdir()
        self.run_cmd('status')
        (self.data / 'splash_locked.list').write_text(self.pkg + ' cache\n')
        (self.root / 'attrs').write_text(str(target) + '\n')
        self.assertEqual(self.run_cmd('unlockall').returncode, 0)
        target.rmdir(); target.symlink_to(self.root, target_is_directory=True)
        self.assertNotEqual(self.run_cmd('apply').returncode, 0)
    def test_interrupted_lock_blocks_mutation(self):
        self.run_cmd('status')
        (self.data / '.splash.lock').mkdir()
        self.assertNotEqual(self.run_cmd('apply').returncode, 0)
        self.assertFalse((self.app / 'cache').exists())
    def test_invalid_record_retained(self):
        self.run_cmd('status')
        (self.data / 'splash_locked.list').write_text('com.example.app ../outside\n')
        self.assertNotEqual(self.run_cmd('unlockall').returncode, 0)
        self.assertTrue((self.data / 'splash_locked.list').read_text())

    def test_new_target_inherits_parent_owner(self):
        if os.geteuid() == 0:
            os.chown(self.app, 12345, 12346)
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        parent, target = self.app.stat(), (self.app / 'cache').stat()
        self.assertEqual((target.st_uid, target.st_gid), (parent.st_uid, parent.st_gid))
        self.assertEqual(self.run_cmd('unlockall').returncode, 0)
        self.assertEqual(((self.app / 'cache').stat().st_uid, (self.app / 'cache').stat().st_gid),
                         (parent.st_uid, parent.st_gid))

    def test_chown_failure_cleans_only_created_placeholder(self):
        self.mock('chown', '#!/bin/sh\nexit 1\n')
        self.assertNotEqual(self.run_cmd('apply').returncode, 0)
        self.assertFalse((self.app / 'cache').exists())
        self.assertFalse((self.data / 'splash_locked.list').read_text())

    def test_chown_failure_does_not_remove_replacement(self):
        self.mock('chown', '#!/bin/sh\nmv "$REPLACE_TARGET" "$REPLACE_TARGET.old"\nprintf valuable > "$REPLACE_TARGET"\nexit 1\n')
        target = self.app / 'cache'
        self.assertNotEqual(self.run_cmd('apply', REPLACE_TARGET=str(target)).returncode, 0)
        self.assertEqual(target.read_text(), 'valuable')
        self.assertFalse((self.data / 'splash_locked.list').read_text())

    def test_existing_record_does_not_recreate_target(self):
        self.run_cmd('status')
        (self.data / 'splash_locked.list').write_text(self.pkg + ' cache S 1:2\n')
        self.assertNotEqual(self.run_cmd('apply').returncode, 0)
        self.assertFalse((self.app / 'cache').exists())

    def test_list_recognizes_strong_record(self):
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        self.assertIn('|已锁定|', self.run_cmd('list').stdout)

    def test_interrupted_strong_transaction_recovers_only_with_known_attributes(self):
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        target = self.app / 'cache'
        (self.root / 'attrs').write_text('')
        self.assertNotEqual(self.run_cmd('unlockall', FAIL_LSATTR='1').returncode, 0)
        self.assertTrue((self.data / 'splash_locked.list').read_text())
        self.assertEqual(self.run_cmd('disable').returncode, 0)
        self.assertTrue(target.exists())
        self.assertFalse((self.data / 'splash_locked.list').read_text())

    def test_apply_retries_strong_pending_record(self):
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        (self.root / 'attrs').write_text('')
        self.assertNotEqual(self.run_cmd('apply', FAIL_LSATTR='1').returncode, 0)
        self.assertTrue((self.data / 'splash_locked.list').read_text())
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        self.assertIn('|已锁定|', self.run_cmd('list').stdout)

    def test_missing_package_record_and_dangling_symlink(self):
        self.assertEqual(self.run_cmd('apply').returncode, 0)
        (self.app / 'cache').unlink()
        self.app.rmdir()
        self.app.symlink_to(self.root / 'absent', target_is_directory=True)
        self.assertNotEqual(self.run_cmd('unlockall').returncode, 0)
        self.assertTrue((self.data / 'splash_locked.list').read_text())
        self.app.unlink()
        self.assertEqual(self.run_cmd('unlockall').returncode, 0)
        self.assertFalse((self.data / 'splash_locked.list').read_text())

if __name__ == '__main__': unittest.main()
