import os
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
        (self.data / "lists" / "source.txt").write_text("source\n")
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
        self.function = text.split("rule_heal() {", 1)[1].split("\n}\n", 1)[0]

    def write_script(self, path, body):
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def run_heal(self, **env):
        variables = dict(os.environ, PATH=f"{self.bin}:/usr/bin:/bin",
                         ADB_DATA=str(self.data), REBUILD_RC="0", MOUNT_RC="0", RULES="10")
        variables.update(env)
        script = 'DATA=$ADB_DATA\nMODDIR=$TEST_MOD\nglog() { echo "$*"; }\nrule_heal() {' + self.function + '\n}\nrule_heal\n'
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
        self.assertIn("未启动重建", result.stdout)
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

    def test_pause_during_rebuild_skips_mount(self):
        self.run_heal(BECOME_PAUSED="1")
        self.assertEqual(self.calls(), ["rebuild"])
        self.assertIn("skipped (inactive)", self.log())

    def test_spawn_failure_keeps_attempt_marker(self):
        self.write_script(self.mod / "scripts" / "spawn.sh", "exit 1\n")
        result = self.run_heal()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("无法启动重建", result.stdout)
        self.assertTrue((self.data / ".autoheal.tried").exists())

    def test_concurrent_heals_start_at_most_one_worker(self):
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(lambda _: self.run_heal(), range(2)))
        self.assertLessEqual(self.calls().count('rebuild'), 1)
        self.assertTrue((self.data / '.autoheal.tried').is_file())


if __name__ == "__main__":
    unittest.main()
