import os
import signal
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/pathlock.sh"


@unittest.skipUnless(os.geteuid() == 0, 'persistence validates root ownership')
class PathlockSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.app = self.root / 'user/0/com.example'
        self.app.mkdir(parents=True)
        self.mod = self.root / "module"
        (self.mod / "scripts").mkdir(parents=True)
        (self.mod / "rules").mkdir()
        script = SCRIPT.read_text().replace(
            "for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do",
            "for p in /nonexistent-test-busybox; do")
        # 将唯一允许的 /data 根映射到测试目录，绝不访问手机的真实数据。
        script = script.replace('/data/', str(self.root) + '/')
        (self.mod / "scripts/pathlock.sh").write_text(script)
        self.data = self.root / "state"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "chattr.log"
        for name, body in {
            "chattr": 'printf "%s\\n" "$*" >> "$LOG"\nexit "${CHATTR_FAIL:-0}"',
            "lsattr": '[ "${LSATTR_FAIL:-0}" != 1 ] || exit 1\nprintf "%s %s\\n" "${ATTR:----------------}" "$2"',
            "toybox": "exit 1",
        }.items():
            f = self.bin / name
            f.write_text("#!/bin/sh\n" + body + "\n")
            f.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), LOG=str(self.log),
                        PATH=str(self.bin) + os.pathsep + os.environ["PATH"])

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, *args, expect_success=True, **env):
        if args[0] in ('enable', 'apply', 'applyall', 'bootapply', 'lockapps') and not (
                (self.data / 'pathlock.exclude.txt').exists() or (self.data / 'pathlock.lock').exists()):
            self.run_script('exclude-setup', '')
        return subprocess.run(["sh", str(self.mod / "scripts/pathlock.sh"), *map(str, args)],
                              env=dict(self.env, **env), text=True, capture_output=True, check=expect_success)

    def rule(self, *paths):
        (self.mod / "rules/pathlock.txt").write_text("".join(str(p) + "\n" for p in paths))

    def calls(self):
        return self.log.read_text() if self.log.exists() else ""

    def fail_publish(self):
        f = self.bin / 'mv'
        f.write_text('#!/bin/sh\nexit 1\n')
        f.chmod(0o755)

    def test_nonempty_and_trash_are_untouched(self):
        f = self.app / "file"
        f.write_text("important")
        d = self.app / "directory"
        d.mkdir()
        (d / "..hidden").write_text("important")
        trash = self.data / "pathlock.trash"
        trash.mkdir(parents=True)
        (trash / "old").write_text("backup")
        self.rule(f, d)
        result = self.run_script("apply")
        self.assertIn("非空", result.stderr)
        self.assertEqual(f.read_text(), "important")
        self.assertEqual((d / "..hidden").read_text(), "important")
        self.assertEqual((trash / "old").read_text(), "backup")
        self.assertEqual(self.calls(), "")

    def test_symlinks_and_preexisting_locks_not_claimed(self):
        target = self.app / "target"
        target.mkdir()
        f = target / "empty"
        f.touch()
        link = self.app / "link"
        link.symlink_to(target, target_is_directory=True)
        self.rule(link / "empty", f)
        self.run_script("apply", ATTR="----i-----------")
        self.assertEqual(self.calls(), "")
        self.assertEqual((self.data / "pathlock_done.txt").read_text(), "")

    def test_unlock_only_recorded_and_preserve_failed(self):
        owned = self.app / "owned"
        other = self.app / "other"
        owned.touch()
        other.touch()
        self.rule(owned, other)
        self.data.mkdir()
        done = self.data / "pathlock_done.txt"
        done.write_text(str(owned) + "\n")
        self.run_script("unlock", str(other), ATTR="----i-----------")
        self.assertEqual(self.calls(), "")
        failed = self.run_script("unlock", ATTR="----i-----------", CHATTR_FAIL="1", expect_success=False)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("unlock-failed=1", failed.stdout)
        self.assertEqual(done.read_text(), str(owned) + "\n")
        self.run_script("unlock", ATTR="----i-----------")
        self.assertEqual(done.read_text(), "")
        self.assertNotIn(str(other), self.calls())

    def test_disable_cancels_boot_reapply_even_when_unlock_fails(self):
        old, new = self.app / 'old', self.app / 'new'
        old.touch()
        new.touch()
        self.rule(new)
        self.data.mkdir()
        marker = self.data / 'pathlock.enable'
        marker.touch()
        done = self.data / 'pathlock_done.txt'
        done.write_text(str(old) + '\n')
        r = self.run_script('disable', ATTR='----i-----------', CHATTR_FAIL='1', expect_success=False)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('desired_off=1', r.stdout)
        self.assertFalse(marker.exists())
        self.assertEqual(done.read_text(), str(old) + '\n')
        calls = self.calls()
        self.run_script('bootapply')
        self.assertEqual(self.calls(), calls)

    def test_apply_preserves_existing_records_and_failure_does_not_record(self):
        old = self.app / "old"
        new = self.app / "new"
        old.touch()
        new.touch()
        original_mode = new.stat().st_mode & 0o777
        self.data.mkdir()
        done = self.data / "pathlock_done.txt"
        done.write_text(str(old) + "\n")
        self.rule(new)
        result = self.run_script("apply", CHATTR_FAIL="1", expect_success=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.data / 'pathlock.pending').read_text(), str(new) + '\n')
        self.assertEqual(done.read_text(), str(old) + "\n")
        self.assertEqual(new.stat().st_mode & 0o777, original_mode)

    def test_empty_app_file_is_locked_and_non_app_path_rejected(self):
        allowed = self.app / 'empty'
        allowed.touch()
        outside = self.root / 'outside'
        outside.touch()
        self.rule(allowed, outside)
        self.run_script('apply')
        self.assertIn('+i ' + str(allowed), self.calls())
        self.assertNotIn(str(outside), self.calls())
        self.assertEqual((self.data / 'pathlock_done.txt').read_text().splitlines(), [str(allowed)])

    def test_user_de_package_root_is_never_locked(self):
        root = self.root / 'user_de/0/com.example'
        root.mkdir(parents=True)
        self.rule(root)
        self.run_script('apply')
        self.assertEqual(self.calls(), '')

    def test_android_data_alias_allowed_but_app_symlink_rejected(self):
        alias = self.root / 'data'
        alias.symlink_to(self.root / 'user/0', target_is_directory=True)
        f = self.app / 'empty'
        f.touch()
        self.rule(alias / 'com.example/empty')
        self.run_script('apply')
        self.assertIn('+i ' + str(alias / 'com.example/empty'), self.calls())

    def test_missing_record_can_be_removed(self):
        self.data.mkdir()
        done = self.data / 'pathlock_done.txt'
        done.write_text(str(self.app / 'missing') + '\n')
        self.run_script('unlock')
        self.assertEqual(done.read_text(), '')

    def test_pending_blocks_mutations_without_unlocking(self):
        f = self.app / 'empty'
        f.touch()
        self.data.mkdir()
        (self.data / 'pathlock.pending').write_text(str(f) + '\n')
        (self.data / 'pathlock_done.txt').write_text(str(f) + '\n')
        self.rule(f)
        for action in ('apply', 'lockapps', 'unlock', 'clear', 'disable'):
            result = self.run_script(action, expect_success=False, ATTR='----i-----------')
            self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), '')
        self.assertIn('pending=1', self.run_script('status').stdout)

    def test_pending_does_not_block_other_owned_paths(self):
        pending = self.app / 'pending'
        owned = self.app / 'owned'
        pending.touch(); owned.touch()
        self.data.mkdir()
        (self.data / 'pathlock.pending').write_text(str(pending) + '\n')
        done = self.data / 'pathlock_done.txt'
        done.write_text(str(pending) + '\n' + str(owned) + '\n')
        result = self.run_script('unlock', expect_success=False, ATTR='----i-----------')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('-i ' + str(owned), self.calls())
        self.assertNotIn('-i ' + str(pending), self.calls())
        self.assertEqual(done.read_text(), str(pending) + '\n')

    def test_unreadable_attributes_never_drop_record(self):
        owned = self.app / 'owned'
        owned.touch()
        self.data.mkdir()
        done = self.data / 'pathlock_done.txt'
        done.write_text(str(owned) + '\n')
        result = self.run_script('unlock', expect_success=False, LSATTR_FAIL='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(done.read_text(), str(owned) + '\n')
        self.assertEqual(self.calls(), '')

    def test_commit_failure_rolls_back_and_preserves_done(self):
        f = self.app / 'empty'
        f.touch()
        self.rule(f)
        self.data.mkdir()
        done = self.data / 'pathlock_done.txt'
        done.write_text('old-record\n')
        self.fail_publish()
        result = self.run_script('apply', expect_success=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(done.read_text(), 'old-record\n')
        self.assertEqual(self.calls().splitlines(), ['+i ' + str(f), '-i ' + str(f)])
        self.assertFalse((self.data / 'pathlock.pending').exists())

    def test_commit_and_rollback_failure_preserves_pending(self):
        f = self.app / 'empty'
        f.touch()
        self.rule(f)
        self.data.mkdir()
        self.fail_publish()
        chattr = self.bin / 'chattr'
        chattr.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$LOG"\n[ "$1" = +i ]\n')
        result = self.run_script('apply', expect_success=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.data / 'pathlock.pending').read_text(), str(f) + '\n')

    def test_existing_mutex_refuses_without_touching_records(self):
        self.data.mkdir()
        (self.data / 'pathlock.lock').mkdir()
        done = self.data / 'pathlock_done.txt'
        done.write_text('old-record\n')
        for command in ('apply', 'lockapps', 'unlock'):
            self.assertNotEqual(self.run_script(command, expect_success=False).returncode, 0)
        self.assertEqual(done.read_text(), 'old-record\n')
        self.assertEqual(self.calls(), '')

    def test_unreadable_empty_path_does_not_block_later_supported_path(self):
        bad = self.app / 'a-unsupported'
        good = self.app / 'b-supported'
        bad.touch(); good.touch()
        self.rule(bad, good)
        (self.bin / 'lsattr').write_text('#!/bin/sh\ncase "$2" in */a-unsupported) exit 1;; esac\nprintf "%s %s\\n" ---------------- "$2"\n')
        result = self.run_script('enable', expect_success=False)
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertIn('attributes_unavailable=1', result.stdout)
        self.assertIn('locked=1', result.stdout)
        self.assertEqual(self.calls().splitlines(), ['+i ' + str(good)])
        self.assertFalse((self.data / 'pathlock.pending').exists())

    def test_status_does_not_create_any_state(self):
        self.run_script('status')
        self.assertFalse(self.data.exists())

    def test_concurrent_lockapps_and_interrupted_apply(self):
        f = self.app / 'empty'
        f.touch()
        self.rule(f)
        self.run_script('exclude-setup', '')
        chattr = self.bin / 'chattr'
        chattr.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$LOG"\n'
                          'touch "$MARKER"\nwhile [ ! -e "$RELEASE" ]; do sleep 0.05; done\n')
        marker, release = self.root / 'marker', self.root / 'release'
        env = dict(self.env, MARKER=str(marker), RELEASE=str(release))
        proc = subprocess.Popen(['sh', str(self.mod / 'scripts/pathlock.sh'), 'apply'],
                                env=env, start_new_session=True,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue(marker.exists())
            self.assertEqual((self.data / 'pathlock.pending').read_text(), str(f) + '\n')
            self.assertNotEqual(self.run_script('lockapps', expect_success=False).returncode, 0)
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate(timeout=5)
            self.assertNotEqual(self.run_script('apply', expect_success=False).returncode, 0)
            self.assertEqual(self.calls().splitlines(), ['+i ' + str(f)])
            self.assertTrue((self.data / 'pathlock.pending').exists())
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()
