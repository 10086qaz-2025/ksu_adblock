import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SnapshotScheduleTest(unittest.TestCase):
    def test_throttle_failure_and_clock_rollback(self):
        guard = (ROOT / 'scripts/guard.sh').read_text()
        body = guard.split('snapshot_tick() {', 1)[1].split('\n}\n', 1)[0]
        script = '''
MODDIR=/module
date() { printf '%s\\n' "$T"; }
sh() { printf '%s\\n' "$*" >> "$CALLS"; return 1; }
snapshot_tick() {''' + body + '''
}
T=100; snapshot_tick
T=101; snapshot_tick
T=399; snapshot_tick
T=400; snapshot_tick
T=bad; snapshot_tick
T=10; snapshot_tick
T=309; snapshot_tick
T=310; snapshot_tick
'''
        with tempfile.TemporaryDirectory() as tmp:
            calls = Path(tmp) / 'calls'
            subprocess.run(['sh', '-c', script], env=dict(os.environ, CALLS=str(calls)), check=True)
            lines = calls.read_text().splitlines()
            self.assertEqual(len(lines), 9)
            self.assertEqual(lines[::3], ['/module/scripts/spawn.sh /dev/null sh /module/scripts/snapshot.sh refresh'] * 3)
            self.assertEqual(lines[1::3], ['/module/scripts/spawn.sh /dev/null sh /module/scripts/appsnapshot.sh refresh'] * 3)
            self.assertEqual(lines[2::3], ['/module/scripts/spawn.sh /dev/null sh /module/scripts/appstatus_snapshot.sh refresh'] * 3)
        self.assertIn('ensure_all; auto_update; snapshot_tick;', guard)


if __name__ == '__main__':
    unittest.main()
