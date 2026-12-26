"""Exercise candidate delivery without touching real mounts or Android paths."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'scripts' / 'adblock.sh'
BOOT_ID = '00000000-0000-0000-0000-000000000001'
CLEAN = b'127.0.0.1 localhost\n::1 localhost ip6-localhost\n'
RULE_A = b'0.0.0.0 ads-a.example.test\n'
RULE_B = b'0.0.0.0 ads-b.example.test\n'


@unittest.skipUnless(os.geteuid() == 0, 'candidate ownership checks require root')
class HostsBootDeliveryTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        module = root / 'module'
        self.script = module / 'scripts/adblock.sh'
        self.rule = module / 'rules/example.txt'
        self.manager = module / 'system/etc/hosts'
        self.system = root / 'system/etc/hosts'
        self.data = root / 'state'
        self.full = self.data / 'hosts.full'
        self.mountinfo = root / 'mountinfo'
        boot_id = root / 'boot_id'
        bin_dir = root / 'bin'
        self.forbidden = root / 'forbidden-calls'
        for directory in (self.script.parent, self.rule.parent, self.manager.parent,
                          self.system.parent, self.data, bin_dir):
            directory.mkdir(parents=True)
        boot_id.write_text(f'{BOOT_ID}\n')
        self.mountinfo.write_text('1 0 8:1 / / rw - ext4 /dev/root rw\n')
        self.manager.write_bytes(b'# ksu_adblock\n' + RULE_A)
        self.full.write_bytes(b'# ksu_adblock\n' + RULE_B)
        self.system.write_bytes(CLEAN)
        self.rule.write_text('ads-a.example.test\n')
        (self.data / 'sources.conf').write_text('example|1|Example|builtin:rules/example.txt\n')
        (self.data / 'whitelist.init').touch()

        # Rewrite only absolute paths, not the manager path under $MODDIR.
        script = re.sub(r'(?<![\w}])/(data|system(?:_ext)?|sdcard)(?=/|["\'\s]|$)',
                        lambda m: str(root / m[1]), SOURCE.read_text())
        script = script.replace('/proc/self/mountinfo', str(self.mountinfo))
        script = script.replace('/proc/sys/kernel/random/boot_id', str(boot_id))
        self.script.write_text(script)
        shutil.copyfile(SOURCE.parent / 'whitelist_txn.sh', self.script.parent / 'whitelist_txn.sh')

        getprop = bin_dir / 'getprop'
        getprop.write_text('#!/bin/sh\n[ "$1" = sys.boot_completed ] || exit 2\nprintf "0\\n"\n')
        getprop.chmod(0o755)
        # Record prohibited calls, including any polling on a busy lock.
        for name in ('mount', 'umount', 'sleep', 'curl', 'wget', 'busybox'):
            stub = bin_dir / name
            awk = 'if [ "$1" = awk ]; then shift; exec awk "$@"; fi\n' if name == 'busybox' else ''
            stub.write_text('#!/bin/sh\n' + awk + 'printf "%s\\n" "${0##*/}" >> "$TEST_FORBIDDEN"\nexit 98\n')
            stub.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('ADB_')}
        self.env.update(ADB_DATA=str(self.data), TEST_FORBIDDEN=str(self.forbidden),
                        PATH=f'{bin_dir}:{os.environ["PATH"]}')

    @staticmethod
    def snapshot(path):
        return path.stat().st_ino, path.read_bytes()

    def run_action(self, action, *, output=None, success=True, **env):
        system_before = self.snapshot(self.system)
        result = subprocess.run(['sh', str(self.script), action], env=self.env | env,
                                text=True, capture_output=True, timeout=10)
        self.assertEqual(self.snapshot(self.system), system_before)
        self.assertFalse(self.forbidden.exists(),
                         self.forbidden.read_text() if self.forbidden.exists() else '')
        self.assertEqual(result.returncode == 0, success, (result.stdout, result.stderr))
        if output is not None:
            self.assertIn(output, result.stdout.splitlines())

    def test_rebuild_updates_equal_length_candidate_until_boot_delivers_it(self):
        self.full.unlink()
        self.run_action('rebuild', output='apply-deferred', ADB_NO_MOUNT='1')
        self.run_action('boot-hosts', output='hosts-boot-prepared=1')
        old = self.snapshot(self.manager)
        self.assertIn(RULE_A, old[1])

        self.rule.write_text('ads-b.example.test\n')
        self.run_action('rebuild', output='apply-deferred', ADB_NO_MOUNT='1')
        candidate = self.full.read_bytes()
        self.assertEqual(candidate, old[1].replace(RULE_A, RULE_B))
        self.assertEqual(len(candidate), len(old[1]))
        self.assertEqual(self.snapshot(self.manager), old)

        with self.manager.open('rb') as old_handle:
            self.run_action('boot-hosts', output='hosts-boot-prepared=1')
            published = self.snapshot(self.manager)
            self.assertNotEqual(published[0], old[0])
            self.assertEqual(published[1], candidate)
            self.assertEqual(old_handle.read(), old[1])
        self.run_action('boot-hosts', output='hosts-boot-prepared=1')
        self.assertEqual(self.snapshot(self.manager), published)

    def test_mount_conflict_does_not_replace_current_manager_file(self):
        baseline = self.mountinfo.read_text()
        manager_before = self.snapshot(self.manager)
        for path, fs in ((self.system, 'ext4'), (self.system.parent, 'ext4'),
                         (self.system.parent.parent, 'overlay')):
            with self.subTest(path=path, fs=fs):
                self.mountinfo.write_text(baseline + f'2 1 8:2 / {path} rw - {fs} /dev/mock rw\n')
                self.run_action('boot-hosts', output='hosts-candidate-pending=1', success=False)
                self.assertEqual(self.snapshot(self.manager), manager_before)

    def simulate_manager_bind(self):
        self.system.unlink()
        os.link(self.manager, self.system)
        self.mountinfo.write_text(self.mountinfo.read_text() +
                                  f'2 1 8:2 /adb/modules/ksu_adblock/system/etc/hosts {self.system} ro - ext4 /dev/mock rw\n')
        # Hard link simulates the retained inode; real bind mounts don't increase nlink.
        stat = Path(self.env['PATH'].split(':')[0]) / 'stat'
        real = shutil.which('stat')
        stat.write_text(f'''#!/bin/sh
if [ "$2" = %d:%i:%h ] && [ "$3" = '{self.system}' ]; then
  v=$('{real}' -c %d:%i "$3") || exit 1; echo "$v:1"
else exec '{real}' "$@"; fi
''')
        stat.chmod(0o755)

    def test_stage_updates_the_disk_copy_not_the_live_inode(self):
        self.simulate_manager_bind()
        live = self.snapshot(self.system)
        self.run_action('stage-hosts', output='hosts-staged-for-reboot=1')
        self.assertEqual(self.snapshot(self.system), live)
        self.assertEqual(self.manager.read_bytes(), self.full.read_bytes())
        self.assertNotEqual(self.manager.stat().st_ino, live[0])

    def test_blacklist_rebuild_automatically_stages_for_next_boot(self):
        self.simulate_manager_bind()
        live = self.snapshot(self.system)
        (self.data / 'blacklist.txt').write_text('https://custom.example.test/path\n')
        self.run_action('rebuild', output='hosts-staged-for-reboot=1', success=False)
        self.assertIn(b'0.0.0.0 custom.example.test\n', self.manager.read_bytes())
        self.assertEqual(self.manager.read_bytes(), self.full.read_bytes())
        self.assertEqual(self.snapshot(self.system), live)

    def test_queue_cancel_and_consume_off_at_clean_boot(self):
        baseline = self.mountinfo.read_text()
        self.simulate_manager_bind()
        before = self.snapshot(self.manager)
        request = self.data / 'hosts.off-next-boot'
        disabled = self.data / 'disabled'
        self.run_action('queue-hosts-off', output='hosts-off-next-boot=1')
        self.assertTrue(request.is_file())
        self.assertFalse(disabled.exists())
        self.assertEqual(self.snapshot(self.manager), before)
        self.run_action('cancel-hosts-off', output='hosts-off-next-boot=0')
        self.assertFalse(request.exists())
        self.run_action('queue-hosts-off', output='hosts-off-next-boot=1')
        self.run_action('boot-hosts', output='hosts-boot-clean=1')
        self.assertTrue(disabled.is_file())
        self.assertFalse(request.exists())
        self.assertEqual(self.manager.read_bytes(), CLEAN)
        self.assertIn(RULE_B, self.full.read_bytes())

    def test_paused_suspended_or_disabled_boot_delivers_clean_hosts(self):
        full_before = self.snapshot(self.full)
        for kind in ('paused', 'suspended', 'disabled'):
            with self.subTest(flag=kind):
                self.manager.write_bytes(b'# ksu_adblock\n' + RULE_A)
                flag = self.data / kind
                flag.touch()
                try:
                    self.run_action('boot-hosts', output='hosts-boot-clean=1')
                    self.assertEqual(self.manager.read_bytes(), CLEAN)
                    self.assertEqual((self.data / 'hosts.clean').read_bytes(), CLEAN)
                    self.assertEqual(self.snapshot(self.full), full_before)
                    self.assertTrue(flag.is_file())
                finally:
                    flag.unlink()

    def test_busy_state_or_build_lock_refuses_without_waiting(self):
        manager_before = self.snapshot(self.manager)
        for name in (f'state.lock.{BOOT_ID}', 'build.lock'):
            with self.subTest(lock=name):
                lock = self.data / name
                lock.mkdir()
                owner = lock / 'pid'
                owner.write_text('existing-owner\n')
                try:
                    self.run_action('boot-hosts', success=False)
                    self.assertEqual(self.snapshot(self.manager), manager_before)
                    self.assertEqual(owner.read_text(), 'existing-owner\n')
                finally:
                    owner.unlink()
                    lock.rmdir()
                self.assertFalse((self.data / f'state.lock.{BOOT_ID}').exists())


if __name__ == '__main__':
    unittest.main()
