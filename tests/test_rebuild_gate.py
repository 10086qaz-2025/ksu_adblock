import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import tempfile
from threading import Barrier
import unittest

HELPER = Path(__file__).resolve().parents[1] / 'scripts/rebuild_gate.sh'
BOOT_A = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
BOOT_B = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'

@unittest.skipUnless(os.geteuid() == 0, 'module data directory is root-owned')
class RebuildGateTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.data = root / 'data'
        self.data.mkdir(mode=0o700)
        bindir = root / 'bin'
        bindir.mkdir()
        cat = bindir / 'cat'
        cat.write_text('#!/bin/sh\nif [ "$1" = /proc/sys/kernel/random/boot_id ]; then echo "$MOCK_BOOT"; else exec /bin/cat "$@"; fi\n')
        cat.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), MOCK_BOOT=BOOT_A,
                        PATH=str(bindir) + os.pathsep + os.environ['PATH'])

    def call(self, **env):
        return subprocess.run(['sh', str(HELPER), 'claim'], env=dict(self.env, **env),
                              capture_output=True, text=True, timeout=5)

    def test_cooperative_concurrent_claims_start_at_most_one(self):
        barrier = Barrier(12)
        def claim(_):
            barrier.wait()
            return self.call()
        with ThreadPoolExecutor(max_workers=12) as pool:
            results = list(pool.map(claim, range(12)))
        self.assertEqual(sum(r.returncode == 0 for r in results), 1)
        marker = self.data / ('.rebuild-auto-attempt.' + BOOT_A)
        self.assertTrue(marker.is_dir())
        self.assertNotEqual(self.call().returncode, 0)
        self.assertTrue(marker.is_dir())

    def test_old_boot_does_not_block_new_boot(self):
        self.assertEqual(self.call().returncode, 0)
        self.assertEqual(self.call(MOCK_BOOT=BOOT_B).returncode, 0)
        self.assertTrue((self.data / ('.rebuild-auto-attempt.' + BOOT_A)).is_dir())
        self.assertTrue((self.data / ('.rebuild-auto-attempt.' + BOOT_B)).is_dir())

    def test_previous_autoheal_marker_and_links_are_preserved(self):
        old = self.data / ('.autoheal.tried.' + BOOT_A)
        old.symlink_to(self.data / 'unknown-target')
        self.assertNotEqual(self.call().returncode, 0)
        self.assertTrue(old.is_symlink())
        self.assertFalse((self.data / ('.rebuild-auto-attempt.' + BOOT_A)).exists())

    def test_invalid_boot_or_untrusted_data_fail_closed(self):
        self.assertNotEqual(self.call(MOCK_BOOT='invalid').returncode, 0)
        self.data.chmod(0o777)
        self.assertNotEqual(self.call().returncode, 0)
        self.assertEqual(list(self.data.iterdir()), [])

if __name__ == '__main__':
    unittest.main()
