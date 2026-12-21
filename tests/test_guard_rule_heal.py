import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest


GUARD = Path(__file__).resolve().parents[1] / "scripts" / "guard.sh"


class RuleHealTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.data = self.root / "data"
        self.mod = self.root / "module"
        self.bin = self.root / "bin"
        for directory in (self.data / "lists", self.mod / "scripts", self.bin):
            directory.mkdir(parents=True)
        shutil.copyfile(GUARD.parent / 'rebuild_gate.sh', self.mod / 'scripts/rebuild_gate.sh')
        (self.data / "lists" / "source.txt").write_text("source\n")
        (self.data / "hosts.full").write_text("")
        self.write_script(self.mod / "scripts" / "spawn.sh", '''
log=$1; shift
"$@" >"$log" 2>&1
exit 0
''')
        self.write_script(self.mod / "scripts" / "adblock.sh", '''
echo "$1" >> "$ADB_DATA/calls"
case "$1" in
  rebuild) [ "$REBUILD_RC" = 0 ] || exit "$REBUILD_RC"
    [ "$BECOME_PAUSED" = 1 ] && : > "$ADB_DATA/paused"
    if [ "$RULES" = 10 ]; then
      printf '0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n0.0.0.0 x\\n' > "$ADB_DATA/hosts.full"
    else
      : > "$ADB_DATA/hosts.full"
    fi ;;
  mount) exit "$MOUNT_RC" ;;
esac
''')
        text = GUARD.read_text()
        self.unknown = text.split("rh_unknown() {", 1)[1].split("\n}\n", 1)[0]
        self.function = text.split("rule_heal() {", 1)[1].split("\n}\n", 1)[0]

    def write_script(self, path, body):
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def run_heal(self, **env):
        variables = dict(os.environ, PATH=f"{self.bin}:/usr/bin:/bin",
                         ADB_DATA=str(self.data), REBUILD_RC="0", MOUNT_RC="0", RULES="10")
        variables.update(env)
        script = ('DATA=$ADB_DATA\nMODDIR=$TEST_MOD\nglog() { echo "$*"; }\n'
                  'rh_unknown() {' + self.unknown + '\n}\nrule_heal() {' + self.function + '\n}\nrule_heal\n')
        variables["TEST_MOD"] = str(self.mod)
        return subprocess.run(["/bin/sh", "-c", script], env=variables,
                              text=True, capture_output=True)

    def calls(self):
        path = self.data / "calls"
        return path.read_text().splitlines() if path.exists() else []

    def log(self):
        return (self.data / "rebuild.log").read_text()

    def test_marker_failure_never_starts(self):
        (self.data / '.autoheal.tried').mkdir()
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("旧预约需人工核查", result.stdout)
        self.assertEqual(self.calls(), [])
        self.assertFalse((self.data / "rebuild.log").exists())

    def test_failed_rebuild_does_not_trust_old_rules(self):
        # Pass the pre-check with a sparse old file; simulate a rebuild that
        # leaves ten stale rules while returning failure.
        self.write_script(self.mod / "scripts" / "adblock.sh", '''
echo "$1" >> "$ADB_DATA/calls"
if [ "$1" = rebuild ]; then
  for i in 1 2 3 4 5 6 7 8 9 10; do echo '0.0.0.0 stale'; done > "$ADB_DATA/hosts.full"
  exit 1
fi
''')
        self.run_heal()
        self.assertEqual(self.calls(), ["rebuild"])
        self.assertIn("failed (rebuild)", self.log())
        self.assertNotIn("mounted", self.log())

    def test_mount_failure_not_reported_as_success(self):
        self.run_heal(MOUNT_RC="1")
        self.assertEqual(self.calls(), ["rebuild", "mount"])
        self.assertIn("failed (mount)", self.log())
        self.assertNotIn("mounted", self.log())

    def test_success_and_skip_are_distinct(self):
        self.run_heal()
        self.assertEqual(self.calls(), ["rebuild", "mount", "status-desc"])
        self.assertIn("autoheal: mounted", self.log())

    def test_few_rules_skip_mount(self):
        self.run_heal(RULES="0")
        self.assertEqual(self.calls(), ["rebuild"])
        self.assertIn("skipped (too few rules)", self.log())

    def test_existing_lock_preserved(self):
        (self.data / "build.lock").mkdir()
        self.run_heal()
        self.assertTrue((self.data / "build.lock").is_dir())
        self.assertEqual(self.calls(), [])

    def test_unknown_source_link_blocks_heal_without_deleting_it(self):
        link = self.data / 'lists' / 'untrusted.txt'
        link.symlink_to(self.data / 'outside')
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('来源文件不可确认', result.stdout)
        self.assertTrue(link.is_symlink())
        self.assertEqual(self.calls(), [])

    def test_pause_during_rebuild_skips_mount(self):
        self.run_heal(BECOME_PAUSED="1")
        self.assertEqual(self.calls(), ["rebuild"])
        self.assertIn("skipped (inactive)", self.log())

    def test_spawn_failure_keeps_attempt_marker(self):
        self.write_script(self.mod / "scripts" / "spawn.sh", "exit 1\n")
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("无法启动重建", result.stdout)
        self.assertEqual(len(list(self.data.glob(".autoheal.tried.*"))), 1)

    def test_concurrent_heals_start_at_most_one_worker(self):
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(lambda _: self.run_heal(), range(2)))
        self.assertLessEqual(self.calls().count('rebuild'), 1)
        self.assertEqual(len(list(self.data.glob('.autoheal.tried.*'))), 1)

    def test_service_reservation_blocks_guard_duplicate(self):
        subprocess.run(['sh', str(self.mod / 'scripts/rebuild_gate.sh'), 'claim'],
                       env=dict(os.environ, ADB_DATA=str(self.data)), check=True, capture_output=True)
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('已预约自动重建', result.stdout)
        self.assertEqual(self.calls(), [])

    def test_preserved_valid_pending_does_not_permanently_block_healing(self):
        pending = self.data / 'rebuild.pending'
        pending.write_text('missing\n')
        result = self.run_heal()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls(), ['rebuild', 'mount', 'status-desc'])
        self.assertEqual(pending.read_text(), 'missing\n')

    def test_unknown_pending_is_preserved_and_blocks_auto_heal(self):
        pending = self.data / 'rebuild.pending'
        pending.symlink_to(self.data / 'foreign')
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('待处理标记状态未知', result.stdout)
        self.assertTrue(pending.is_symlink())
        self.assertEqual(self.calls(), [])

    def test_newer_pending_revision_blocks_automatic_downgrade(self):
        pending = self.data / 'rebuild.pending'
        pending.write_text('999\n')
        with (self.mod / 'scripts' / 'adblock.sh').open('a') as f:
            f.write('\nBUILDREV=131\n')
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('来自较新版本', result.stdout)
        self.assertEqual(pending.read_text(), '999\n')
        self.assertEqual(self.calls(), [])

    def test_actual_rebuild_entry_writes_correlated_ack(self):
        helper = GUARD.parent / 'rebuild_ack.sh'
        shutil.copyfile(helper, self.mod / 'scripts/rebuild_ack.sh')
        self.write_script(self.mod / 'scripts' / 'adblock.sh', '''
echo "$1" >> "$ADB_DATA/calls"
if [ "$1" = rebuild ]; then
  sh "$TEST_MOD/scripts/rebuild_ack.sh" entered "$ADB_REBUILD_ACK_DIR" "$$" || exit 1
  i=0; while [ "$i" -lt 10 ]; do echo '0.0.0.0 test'; i=$((i+1)); done > "$ADB_DATA/hosts.full"
fi
''')
        result = self.run_heal()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        summary = subprocess.run(['sh', str(self.mod / 'scripts/rebuild_ack.sh'), 'summary'],
                                 env=dict(os.environ, ADB_DATA=str(self.data)),
                                 text=True, capture_output=True, check=True)
        self.assertIn('rebuild_ack_jobs=1\n', summary.stdout)
        self.assertIn('rebuild_ack_entered=1\n', summary.stdout)
        self.assertIn('rebuild_ack_unconfirmed=0\n', summary.stdout)

    def test_previous_boot_marker_does_not_block(self):
        (self.data / '.autoheal.tried.00000000-0000-0000-0000-000000000000').touch()
        self.run_heal()
        self.assertEqual(self.calls().count('rebuild'), 1)

    def test_legacy_marker_blocks_and_is_preserved(self):
        marker = self.data / '.autoheal.tried'
        marker.touch()
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('人工核查', result.stdout)
        self.assertEqual(self.calls(), [])
        self.assertTrue(marker.exists())

    def test_healthy_rules_do_not_warn_about_legacy_marker(self):
        (self.data / '.autoheal.tried').touch()
        (self.data / 'hosts.full').write_text('0.0.0.0 example\n' * 10)
        result = self.run_heal()
        self.assertEqual(result.returncode, 0)
        self.assertNotIn('旧预约', result.stdout)
        self.assertEqual(self.calls(), [])

    def test_legacy_warning_once_per_process(self):
        (self.data / '.autoheal.tried').touch()
        variables = dict(os.environ, ADB_DATA=str(self.data), TEST_MOD=str(self.mod))
        script = ('DATA=$ADB_DATA\nMODDIR=$TEST_MOD\nglog() { echo "$*"; }\n'
                  'rh_unknown() {' + self.unknown + '\n}\n'
                  'rule_heal() {' + self.function + '\n}\nrule_heal\nrule_heal\n')
        result = subprocess.run(['/bin/sh', '-c', script], env=variables,
                                text=True, capture_output=True)
        self.assertEqual(result.stdout.count('旧预约需人工核查'), 1)
        self.assertEqual(self.calls(), [])

    def test_missing_rules_are_healed(self):
        (self.data / 'hosts.full').unlink()
        result = self.run_heal()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.calls(), ['rebuild', 'mount', 'status-desc'])

    def test_dangling_rules_link_is_unknown_and_preserved(self):
        path = self.data / 'hosts.full'
        path.unlink()
        path.symlink_to(self.data / 'missing-target')
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('不可读', result.stdout)
        self.assertEqual(self.calls(), [])
        self.assertTrue(path.is_symlink())
        self.assertFalse((self.data / 'missing-target').exists())

    def test_rule_count_failure_is_unknown(self):
        self.write_script(self.bin / 'grep', 'exit 2\n')
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('规则计数失败', result.stdout)
        self.assertEqual(self.calls(), [])

    def test_unknown_reasons_are_deduplicated_and_reset(self):
        path = self.data / 'hosts.full'
        path.unlink()
        path.symlink_to(self.data / 'missing-target')
        self.write_script(self.bin / 'grep', 'exit 2\n')
        variables = dict(os.environ, ADB_DATA=str(self.data), TEST_MOD=str(self.mod),
                         PATH=f'{self.bin}:/usr/bin:/bin')
        script = ('DATA=$ADB_DATA\nMODDIR=$TEST_MOD\nglog() { echo "$*"; }\n'
                  'rh_unknown() {' + self.unknown + '\n}\n'
                  'rule_heal() {' + self.function + '\n}\n'
                  'rule_heal; rule_heal\n'
                  'rm "$DATA/hosts.full"; : > "$DATA/hosts.full"\n'
                  'rule_heal; rule_heal\n'
                  'rm "$DATA/hosts.full"; ln -s missing-target "$DATA/hosts.full"\n'
                  'rule_heal; rule_heal\n')
        result = subprocess.run(['/bin/sh', '-c', script], env=variables,
                                text=True, capture_output=True)
        self.assertEqual(result.stdout.count('规则副本不可读'), 2)
        self.assertEqual(result.stdout.count('规则计数失败'), 1)
        self.assertEqual(self.calls(), [])

    def test_healthy_rules_reset_unknown_warning(self):
        path = self.data / 'hosts.full'
        path.unlink()
        path.symlink_to('missing-target')
        variables = dict(os.environ, ADB_DATA=str(self.data), TEST_MOD=str(self.mod))
        script = ('DATA=$ADB_DATA\nMODDIR=$TEST_MOD\nglog() { echo "$*"; }\n'
                  'rh_unknown() {' + self.unknown + '\n}\n'
                  'rule_heal() {' + self.function + '\n}\n'
                  'rule_heal; rule_heal\n'
                  'rm "$DATA/hosts.full"\n'
                  'i=0; while [ "$i" -lt 10 ]; do echo "0.0.0.0 x" >> "$DATA/hosts.full"; i=$((i+1)); done\n'
                  'rule_heal\nrm "$DATA/hosts.full"; ln -s missing-target "$DATA/hosts.full"\n'
                  'rule_heal\n')
        result = subprocess.run(['/bin/sh', '-c', script], env=variables,
                                text=True, capture_output=True)
        self.assertEqual(result.stdout.count('规则副本不可读'), 2)
        self.assertEqual(self.calls(), [])


if __name__ == "__main__":
    unittest.main()
