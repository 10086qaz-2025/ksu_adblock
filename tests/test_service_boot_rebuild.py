import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest


SERVICE = Path(__file__).resolve().parents[1] / "service.sh"


class BootRebuildTest(unittest.TestCase):
    def test_untrusted_data_symlink_never_touches_target(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            outside = root / 'foreign'
            outside.mkdir()
            pid = outside / 'guard.pid'
            pid.write_text('user-owned')
            data = root / 'data'
            data.symlink_to(outside, target_is_directory=True)
            service = root / 'service.sh'
            source = SERVICE.read_text().split('# 把运行状态写回 module.prop')[0]
            service.write_text(source.replace('DATA=/data/adb/ksu_adblock', f"DATA='{data}'", 1))
            result = subprocess.run(['sh', str(service)], capture_output=True, timeout=5)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(pid.read_text(), 'user-owned')
            self.assertTrue(data.is_symlink())

    def run_boot(self, *, pending=True, full=0, module=0, rebuild_rc=0,
                 rebuilt=0, mount_rc=0, flag=None, runs=1, preclaim=False, full_link=False, legacy=False, expect_ack=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            data = root / "data"
            mod = root / "module"
            scripts = mod / "scripts"
            hosts = mod / "system/etc/hosts"
            bin_dir = root / "bin"
            data.mkdir()
            scripts.mkdir(parents=True)
            hosts.parent.mkdir(parents=True)
            bin_dir.mkdir()
            rules = lambda n: "".join(f"0.0.0.0 host{i}\n" for i in range(n))
            (data / "hosts.full").write_text(rules(full))
            if full_link:
                (data / 'hosts.full').unlink()
                (data / 'hosts.full').symlink_to(data / 'unowned-target')
            hosts.write_text(rules(module))
            if pending == 'link':
                (data / 'foreign').write_text('do not modify')
                (data / 'rebuild.pending').symlink_to(data / 'foreign')
            elif pending == 'malformed':
                (data / 'rebuild.pending').write_text('not-a-request\n')
            elif pending == 'future':
                (data / 'rebuild.pending').write_text('999\n')
            elif pending:
                (data / "rebuild.pending").write_text('missing\n' if full < 10 else '131\n')
            if flag:
                (data / flag).touch()
            if legacy:
                (data / '.autoheal.tried').write_text('unknown-owner')
            (bin_dir / "getprop").write_text("#!/bin/sh\necho 1\n")
            (bin_dir / "getprop").chmod(0o755)
            (scripts / "adblock.sh").write_text('''#!/bin/sh
BUILDREV=131
echo "$1:${ADB_NO_MOUNT:-0}" >> "$ADB_DATA/${TEST_PHASE:-service}.calls"
case "$1" in
  rebuild)
    if [ -n "${ADB_REBUILD_ACK_DIR:-}" ]; then
      sh "$TEST_MOD/scripts/rebuild_ack.sh" entered "$ADB_REBUILD_ACK_DIR" "$$" || exit 1
    fi
    if [ "$REBUILT" -gt 0 ]; then
      : > "$ADB_DATA/hosts.full"
      i=0; while [ "$i" -lt "$REBUILT" ]; do
        echo "0.0.0.0 host$i" >> "$ADB_DATA/hosts.full"
        i=$((i + 1))
      done
    fi
    [ "$REBUILD_RC" = 0 ] && echo 131 > "$ADB_DATA/build.rev"
    exit "$REBUILD_RC" ;;
  mount) exit "$MOUNT_RC" ;;
esac
''')
            (scripts / "spawn.sh").write_text('#!/bin/sh\nshift\n"$@"\n')
            shutil.copyfile(SERVICE.parent / 'scripts/rebuild_gate.sh', scripts / 'rebuild_gate.sh')
            shutil.copyfile(SERVICE.parent / 'scripts/rebuild_ack.sh', scripts / 'rebuild_ack.sh')
            boot_safety = mod / 'post-fs-data.sh'
            boot_safety.write_text((SERVICE.parent / 'post-fs-data.sh').read_text().replace(
                'DATA=/data/adb/ksu_adblock', f"DATA='{data}'", 1))
            boot_id = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
            previous_boot = '00000000-0000-0000-0000-000000000000'
            if previous_boot == boot_id:
                previous_boot = '00000000-0000-0000-0000-000000000001'
            record = data / 'boot-safety.v1'
            record.write_text(f'{previous_boot} 1\n')
            record.chmod(0o600)
            (data / 'boot_count').write_text('legacy record\n')
            # Run only the actual boot mount section; later daemon/APK work is unrelated.
            source = SERVICE.read_text().split('# 把运行状态写回 module.prop')[0]
            source = source.replace('DATA=/data/adb/ksu_adblock', f"DATA='{data}'", 1)
            service = mod / "service.sh"
            service.write_text(source)
            env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}",
                       ADB_DATA=str(data), ADB_NO_MOUNT='0', TEST_MOD=str(mod), REBUILD_RC=str(rebuild_rc),
                       REBUILT=str(rebuilt), MOUNT_RC=str(mount_rc))
            early_env = dict(env, TEST_PHASE='early')
            for action in ([], ['status'], []):
                subprocess.run(['sh', str(boot_safety), *action], env=early_env,
                               check=True, capture_output=True, timeout=10)
            self.assertEqual(record.read_text(), f'{boot_id} 2\n')
            self.assertEqual((data / 'early.calls').read_text().splitlines(), ['boot-hosts:0'])
            if preclaim:
                subprocess.run(['sh', str(scripts / 'rebuild_gate.sh'), 'claim'], env=env, check=True, capture_output=True)
            for _ in range(runs):
                subprocess.run(['sh', str(service)], env=env, check=True, timeout=10)
            self.assertEqual(record.read_text(), f'{boot_id} 0\n')
            self.assertEqual((data / 'boot_count').read_text(), 'legacy record\n')
            if pending == 'link':
                self.assertTrue((data / 'rebuild.pending').is_symlink())
                self.assertEqual((data / 'foreign').read_text(), 'do not modify')
            if pending == 'malformed':
                self.assertEqual((data / 'rebuild.pending').read_text(), 'not-a-request\n')
            if pending == 'future':
                self.assertEqual((data / 'rebuild.pending').read_text(), '999\n')
            if legacy:
                self.assertEqual((data / '.autoheal.tried').read_text(), 'unknown-owner')
            if expect_ack:
                summary = subprocess.run(['sh', str(scripts / 'rebuild_ack.sh'), 'summary'], env=env,
                                         check=True, capture_output=True, text=True)
                self.assertIn('rebuild_ack_entered=1\n', summary.stdout)
            service_calls = data / 'service.calls'
            calls = service_calls.read_text().splitlines() if service_calls.exists() else []
            self.assertNotIn('boot-hosts:0', calls)
            return calls, (data / 'rebuild.pending').exists()

    def test_failed_pending_rebuild_not_repeated(self):
        calls, pending = self.run_boot(rebuild_rc=1)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertTrue(pending)

    def test_success_too_few_rules_is_not_rebuilt_twice(self):
        calls, pending = self.run_boot(rebuilt=3)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertTrue(pending)

    def test_success_preserves_pending_and_mount_failure_does_too(self):
        calls, pending = self.run_boot(rebuilt=10)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertTrue(pending)  # old/unknown request is never deleted automatically
        calls, pending = self.run_boot(rebuilt=10, mount_rc=1)
        self.assertEqual(calls, ['rebuild:1', 'mount:0', 'mount:0'])
        self.assertTrue(pending)

    def test_without_pending_safety_rebuild_still_runs(self):
        calls, pending = self.run_boot(pending=False, rebuilt=10)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertFalse(pending)

    def test_disabled_or_suspended_never_mounts(self):
        for flag in ('disabled', 'suspended'):
            with self.subTest(flag=flag):
                calls, pending = self.run_boot(flag=flag, rebuilt=10)
                self.assertEqual(calls, [])
                self.assertTrue(pending)

    def test_existing_rules_background_failure_still_mounts_existing_rules(self):
        calls, pending = self.run_boot(full=10, rebuild_rc=1)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertTrue(pending)

    @unittest.skipUnless(os.geteuid() == 0, 'ACK protocol requires root ownership')
    def test_failed_background_rebuild_still_records_actual_entry(self):
        calls, pending = self.run_boot(full=10, rebuild_rc=1, expect_ack=True)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertTrue(pending)

    def test_soft_service_restart_does_not_resubmit_automatic_rebuild(self):
        calls, pending = self.run_boot(full=10, rebuild_rc=1, runs=2)
        self.assertEqual(calls, ['rebuild:1', 'mount:0', 'mount:0'])
        self.assertTrue(pending)

    def test_soft_service_restart_does_not_repeat_synchronous_rebuild(self):
        calls, pending = self.run_boot(full=0, rebuild_rc=1, runs=2)
        self.assertEqual(calls.count('rebuild:1'), 1)
        self.assertTrue(pending)

    def test_guard_reservation_blocks_service_duplicate(self):
        calls, pending = self.run_boot(full=10, preclaim=True)
        self.assertEqual(calls, ['mount:0'])
        self.assertTrue(pending)

    def test_unknown_legacy_marker_is_never_removed_or_retried(self):
        calls, pending = self.run_boot(full=0, legacy=True)
        self.assertEqual(calls, [])
        self.assertTrue(pending)

    def test_satisfied_request_is_preserved_without_rebuilding_again(self):
        calls, pending = self.run_boot(full=10, rebuilt=10, runs=2)
        self.assertEqual(calls.count('rebuild:1'), 1)
        self.assertTrue(pending)

    def test_unknown_request_or_rules_never_trigger_automatic_work(self):
        for pending, link in (('link', False), ('malformed', False), (True, True)):
            with self.subTest(pending=pending, rules_link=link):
                calls, still_pending = self.run_boot(pending=pending, full=10, full_link=link)
                self.assertEqual(calls, [])
                self.assertTrue(still_pending)

    def test_request_for_newer_revision_is_preserved_without_downgrade(self):
        for count in (0, 10):
            with self.subTest(count=count):
                calls, pending = self.run_boot(pending='future', full=count)
                self.assertEqual(calls, [])
                self.assertTrue(pending)

    def test_existing_rules_background_mount_checks_paused(self):
        calls, pending = self.run_boot(full=10, rebuilt=10, flag='paused')
        # Failed/mock resume leaves paused in place; no background rebuild follows.
        self.assertEqual(calls, ['resume:0'])
        self.assertTrue(pending)


if __name__ == '__main__':
    unittest.main()
