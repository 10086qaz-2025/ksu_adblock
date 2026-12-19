import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SERVICE = Path(__file__).resolve().parents[1] / "service.sh"


class BootRebuildTest(unittest.TestCase):
    def run_boot(self, *, pending=True, full=0, module=0, rebuild_rc=0,
                 rebuilt=0, mount_rc=0, flag=None):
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
            hosts.write_text(rules(module))
            if pending:
                (data / "rebuild.pending").touch()
            if flag:
                (data / flag).touch()
            (bin_dir / "getprop").write_text("#!/bin/sh\necho 1\n")
            (bin_dir / "getprop").chmod(0o755)
            (scripts / "adblock.sh").write_text('''#!/bin/sh
echo "$1:${ADB_NO_MOUNT:-0}" >> "$ADB_DATA/calls"
case "$1" in
  rebuild)
    if [ "$REBUILT" -gt 0 ]; then
      : > "$ADB_DATA/hosts.full"
      i=0; while [ "$i" -lt "$REBUILT" ]; do
        echo "0.0.0.0 host$i" >> "$ADB_DATA/hosts.full"
        i=$((i + 1))
      done
    fi
    exit "$REBUILD_RC" ;;
  mount) exit "$MOUNT_RC" ;;
esac
''')
            (scripts / "spawn.sh").write_text('#!/bin/sh\nshift\n"$@"\n')
            # Run only the actual boot mount section; later daemon/APK work is unrelated.
            source = SERVICE.read_text().split('# 把运行状态写回 module.prop')[0]
            source = source.replace('DATA=/data/adb/ksu_adblock', f"DATA='{data}'", 1)
            service = mod / "service.sh"
            service.write_text(source)
            env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}",
                       ADB_DATA=str(data), REBUILD_RC=str(rebuild_rc),
                       REBUILT=str(rebuilt), MOUNT_RC=str(mount_rc))
            subprocess.run(['sh', str(service)], env=env, check=True, timeout=10)
            calls = (data / 'calls').read_text().splitlines() if (data / 'calls').exists() else []
            return calls, (data / 'rebuild.pending').exists()

    def test_failed_pending_rebuild_not_repeated(self):
        calls, pending = self.run_boot(rebuild_rc=1)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertTrue(pending)

    def test_success_too_few_rules_retains_existing_fallback(self):
        calls, pending = self.run_boot(rebuilt=3)
        self.assertEqual(calls, ['rebuild:1', 'rebuild:1', 'mount:0'])
        self.assertTrue(pending)

    def test_success_clears_pending_only_after_mount(self):
        calls, pending = self.run_boot(rebuilt=10)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertFalse(pending)
        calls, pending = self.run_boot(rebuilt=10, mount_rc=1)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertTrue(pending)

    def test_without_pending_safety_rebuild_still_runs(self):
        calls, pending = self.run_boot(pending=False, rebuilt=10)
        self.assertEqual(calls, ['rebuild:1', 'mount:0'])
        self.assertFalse(pending)

    def test_disabled_or_suspended_never_mounts(self):
        for flag in ('disabled', 'suspended'):
            with self.subTest(flag=flag):
                calls, pending = self.run_boot(flag=flag, rebuilt=10)
                self.assertEqual(calls, ['rebuild:1'])
                self.assertTrue(pending)

    def test_existing_rules_background_failure_does_not_mount(self):
        calls, pending = self.run_boot(full=10, rebuild_rc=1)
        self.assertEqual(calls, ['rebuild:1'])
        self.assertTrue(pending)

    def test_existing_rules_background_mount_checks_paused(self):
        calls, pending = self.run_boot(full=10, rebuilt=10, flag='paused')
        # paused without suspended triggers resume before the background rebuild.
        self.assertEqual(calls, ['resume:0', 'rebuild:1', 'status-desc:0'])
        self.assertTrue(pending)


if __name__ == '__main__':
    unittest.main()
