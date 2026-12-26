#!/usr/bin/env python3
"""Isolated boot-safety tests: paths and boot ID redirected to a temporary tree."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1] / 'post-fs-data.sh'
A = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
B = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
C = 'cccccccc-cccc-cccc-cccc-cccccccccccc'
D = 'dddddddd-dddd-dddd-dddd-dddddddddddd'

class BootSafetyTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name); self.data = self.base / 'state'; self.data.mkdir(mode=0o700)
        self.module = self.base / 'module'; self.module.mkdir(mode=0o700)
        self.boot = self.base / 'kernel-boot-id'; self.boot.write_text(A + '\n')
        text = SOURCE.read_text().replace('/data/adb/ksu_adblock', str(self.data))
        text = text.replace('/proc/sys/kernel/random/boot_id', str(self.boot))
        self.script = self.module / 'post-fs-data.sh'; self.script.write_text(text)
        self.record = self.data / 'boot-safety.v1'

    def run_script(self, *args):
        return subprocess.run(['sh', str(self.script), *args], text=True, capture_output=True, timeout=15)

    def put(self, boot, count):
        self.record.write_text(f'{boot} {count}\n'); self.record.chmod(0o600)

    def test_boots_soft_restart_and_reset(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.record.read_text(), f'{A} 0\n')
        self.assertEqual(self.run_script().returncode, 0)
        self.boot.write_text(B + '\n'); self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.record.read_text(), f'{B} 1\n')
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.record.read_text(), f'{B} 1\n')
        self.assertEqual(self.run_script('reset').returncode, 0)
        self.assertEqual(self.record.read_text(), f'{B} 0\n')

    def test_status_is_read_only_and_does_not_expose_boot_id(self):
        result = self.run_script('status')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.strip(), 'boot_safety=uninitialized')
        self.assertFalse(self.record.exists())
        self.assertFalse((self.data / 'boot-safety.lock').exists())
        self.put(A, 2)
        before = self.record.read_bytes()
        result = self.run_script('status')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, 'boot_safety=current\nboot_safety_count=2\n')
        self.assertNotIn(A, result.stdout)
        self.assertEqual(self.record.read_bytes(), before)
        self.boot.write_text(B + '\n')
        result = self.run_script('status')
        self.assertEqual(result.stdout.strip(), 'boot_safety=previous-boot')
        self.assertEqual(self.record.read_bytes(), before)

    def test_three_distinct_failures_disable_without_hosts_changes(self):
        self.put(A, 0)
        for boot in (B, C, D):
            self.boot.write_text(boot + '\n'); self.assertEqual(self.run_script().returncode, 0)
        self.assertTrue((self.module / 'disable').is_file())
        self.assertEqual(self.record.read_text(), f'{D} 3\n')
        self.assertFalse((self.module / 'system').exists())

    def test_invalid_record_and_symlink_do_not_change_external_file(self):
        outside = self.base / 'outside'; outside.write_text('do not touch\n')
        for name in ('boot_id', 'boot_count', 'safety.log'):
            (self.data / name).symlink_to(outside)
        self.record.symlink_to(outside)
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertEqual(outside.read_text(), 'do not touch\n')
        self.assertFalse((self.module / 'disable').exists())
        self.record.unlink()
        for value in ('broken\n', f'{A} 9\n', f'{A} -1\n', f'{A} 1\nextra\n'):
            self.record.write_text(value); self.record.chmod(0o600)
            self.assertNotEqual(self.run_script().returncode, 0)
            self.assertEqual(self.record.read_text(), value)

    def test_hardlink_invalid_boot_and_held_lock_fail_closed(self):
        self.put(A, 1); other = self.base / 'other'; os.link(self.record, other)
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertEqual(other.read_text(), f'{A} 1\n')
        other.unlink(); self.boot.write_text('not-a-uuid\n')
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertEqual(self.record.read_text(), f'{A} 1\n')
        self.boot.write_text(B + '\n'); (self.data / 'boot-safety.lock').mkdir()
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertEqual(self.record.read_text(), f'{A} 1\n')

    def test_stale_per_boot_lock_from_previous_boot_does_not_block(self):
        # 上一轮被强杀/断电留下的 boot_id 锁不应挡住这一次开机。
        (self.data / f'boot-safety.lock.{B}').mkdir()
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.record.read_text(), f'{A} 0\n')
        self.assertTrue((self.data / f'boot-safety.lock.{B}').is_dir())

    def test_current_boot_lock_and_legacy_fixed_lock_still_block(self):
        (self.data / f'boot-safety.lock.{A}').mkdir()
        self.assertNotEqual(self.run_script().returncode, 0)
        (self.data / f'boot-safety.lock.{A}').rmdir()
        (self.data / 'boot-safety.lock').mkdir()
        self.assertNotEqual(self.run_script().returncode, 0)

    def test_reset_requires_current_boot_and_disable_link_is_untouched(self):
        self.put(A, 2); self.boot.write_text(B + '\n')
        self.assertNotEqual(self.run_script('reset').returncode, 0)
        other = self.base / 'other'; other.write_text('keep')
        (self.module / 'disable').symlink_to(other)
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertEqual(other.read_text(), 'keep')
        self.assertEqual(self.record.read_text(), f'{A} 2\n')

    def test_bad_permissions_and_prop_links_are_not_modified(self):
        self.put(A, 1); self.record.chmod(0)
        self.boot.write_text(B + '\n')
        outside = self.base / 'outside'; outside.write_text('keep\n')
        (self.module / 'module.prop').symlink_to(outside)
        (self.module / 'module.prop.bak').symlink_to(outside)
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertEqual(outside.read_text(), 'keep\n')
        self.assertFalse((self.module / 'disable').exists())
        self.record.chmod(0o600)
        self.assertEqual(self.record.read_text(), f'{A} 1\n')

if __name__ == '__main__': unittest.main()
