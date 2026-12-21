import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'scripts' / 'observe.sh'
SERVICE = Path(__file__).resolve().parents[1] / 'service.sh'


class ObserveConcurrency(unittest.TestCase):
    def setUp(self):
        if not shutil.which('cc'):
            self.skipTest('C compiler unavailable')
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.module = self.root / 'module'
        (self.module / 'scripts').mkdir(parents=True)
        (self.module / 'bin' / 'arm64-v8a').mkdir(parents=True)
        shutil.copy(SCRIPT, self.module / 'scripts' / 'observe.sh')
        self.binary = self.module / 'bin' / 'arm64-v8a' / 'xguard-monitor'
        source = self.root / 'monitor.c'
        source.write_text('''#include <unistd.h>
#include <signal.h>
#include <stdlib.h>
int main(void) {
  if (getenv("IGNORE_TERM")) signal(SIGTERM, SIG_IGN);
  for (;;) pause();
}
''')
        subprocess.run(['cc', str(source), '-o', str(self.binary)], check=True)
        self.bin = self.root / 'commands'
        self.bin.mkdir()
        getprop = self.bin / 'getprop'
        getprop.write_text('#!/bin/sh\necho arm64-v8a\n')
        getprop.chmod(0o755)
        self.data = self.root / 'state'
        self.data.mkdir()
        (self.data / 'observe.enable').touch()
        self.env = dict(os.environ, ADB_DATA=str(self.data),
                        PATH=str(self.bin) + os.pathsep + os.environ['PATH'])

    def tearDown(self):
        pidfile = self.data / 'observe.pid'
        if pidfile.exists():
            try:
                pid = int(pidfile.read_text())
                if os.readlink(f'/proc/{pid}/exe') == str(self.binary):
                    os.kill(pid, signal.SIGKILL)
            except (ValueError, OSError):
                pass
        self.tmp.cleanup()

    def run_action(self, action, **env):
        return subprocess.run(['sh', str(self.module / 'scripts/observe.sh'), action],
                              env=dict(self.env, **env), capture_output=True, text=True,
                              timeout=15)

    def test_concurrent_start_and_stop(self):
        cmd = ['sh', str(self.module / 'scripts/observe.sh'), 'start']
        children = [subprocess.Popen(cmd, env=self.env, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True) for _ in range(16)]
        results = [p.communicate(timeout=15) for p in children]
        self.assertTrue(any(out.strip() in ('ok', 'already') for out, _ in results))
        pid = int((self.data / 'observe.pid').read_text())
        self.assertEqual(os.readlink(f'/proc/{pid}/exe'), str(self.binary))
        proc = Path('/proc')
        matches = []
        for p in proc.iterdir():
            if p.name.isdigit():
                try:
                    if os.readlink(p / 'exe') == str(self.binary):
                        matches.append(int(p.name))
                except OSError:
                    pass
        self.assertEqual(matches, [pid])
        self.assertEqual(self.run_action('stop').returncode, 0)
        self.assertFalse((self.data / 'observe.pid').exists())

    def test_unknown_pid_is_preserved_and_never_signalled(self):
        pidfile = self.data / 'observe.pid'
        pidfile.write_text(str(os.getpid()))
        self.assertIn('running=unknown', self.run_action('status').stdout)
        for action in ('start', 'stop', 'disable'):
            result = self.run_action(action)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(pidfile.read_text(), str(os.getpid()))

    def test_lock_is_fail_closed(self):
        (self.data / 'observe.lock').mkdir()
        for action in ('start', 'bootstart', 'stop', 'enable', 'disable'):
            self.assertNotEqual(self.run_action(action).returncode, 0)
        self.assertTrue((self.data / 'observe.lock').is_dir())

    def test_unstoppable_process_keeps_pid(self):
        self.assertEqual(self.run_action('start', IGNORE_TERM='1').returncode, 0)
        pidfile = self.data / 'observe.pid'
        result = self.run_action('stop')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(pidfile.exists())

    def test_unknown_extra_monitor_is_not_killed(self):
        self.assertEqual(self.run_action('start').returncode, 0)
        extra = subprocess.Popen([str(self.binary)], env=self.env)
        try:
            self.assertIn('running=unknown', self.run_action('status').stdout)
            result = self.run_action('stop')
            self.assertNotEqual(result.returncode, 0)
            self.assertIsNone(extra.poll())
            self.assertTrue((self.data / 'observe.pid').exists())
        finally:
            extra.kill()
            extra.wait(timeout=5)

    def test_clear_write_failure_is_reported(self):
        (self.data / 'observe.json').mkdir()
        result = self.run_action('clear')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('ok', result.stdout)

    def test_delayed_bootstart_rechecks_after_disable(self):
        self.assertIn('observe.sh bootstart', SERVICE.read_text())
        # 模拟 service 排队后用户关闭，延迟动作随后执行。
        self.assertEqual(self.run_action('disable').returncode, 0)
        result = self.run_action('bootstart')
        self.assertEqual(result.returncode, 0)
        self.assertIn('disabled', result.stdout)
        self.assertFalse((self.data / 'observe.pid').exists())

    def test_bootstart_check_and_disable_share_lock(self):
        # 在 bootstart 成功拿锁后暂停，验证 disable 无法穿过检查和启动之间。
        mkdir = self.bin / 'mkdir'
        mkdir.write_text('''#!/bin/sh
if [ "$WAIT_LOCK" = 1 ] && [ "$1" = "$ADB_DATA/observe.lock" ]; then
  /bin/mkdir "$@" || exit $?
  : > "$ADB_DATA/ready"
  while [ ! -e "$ADB_DATA/release" ]; do /bin/sleep 0.02; done
  exit 0
fi
exec /bin/mkdir "$@"
''')
        mkdir.chmod(0o755)
        cmd = ['sh', str(self.module / 'scripts/observe.sh'), 'bootstart']
        p = subprocess.Popen(cmd, env=dict(self.env, WAIT_LOCK='1'),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            deadline = time.monotonic() + 5
            while not (self.data / 'ready').exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue((self.data / 'ready').exists())
            self.assertNotEqual(self.run_action('disable').returncode, 0)
            self.assertTrue((self.data / 'observe.enable').exists())
            (self.data / 'release').touch()
            out, err = p.communicate(timeout=15)
            self.assertEqual(p.returncode, 0, (out, err))
            self.assertEqual(self.run_action('disable').returncode, 0)
            self.assertFalse((self.data / 'observe.pid').exists())
        finally:
            (self.data / 'release').touch()
            if p.poll() is None:
                p.kill()
                p.communicate(timeout=5)

    def test_background_rebuild_reports_actual_result(self):
        # 只抽取 service 的后台 shell 片段执行，全部路径与命令均在临时目录。
        service = SERVICE.read_text()
        marker = 'sh "$MODDIR/scripts/spawn.sh" "$DATA/rebuild.log" sh -c \'\n'
        body = service.split(marker, 1)[1].split("\n    ' _ \"$MODDIR\"", 1)[0]
        adblock = self.module / 'scripts' / 'adblock.sh'
        adblock.write_text('''#!/bin/sh
case "$1" in
  rebuild) exit "${REBUILD_RC:-0}" ;;
  mount) exit "${MOUNT_RC:-0}" ;;
  status-desc) exit 0 ;;
esac
exit 1
''')
        (self.data / 'hosts.full').write_text('0.0.0.0 example.test\n' * 12)
        pending = self.data / 'rebuild.pending'
        for rebuild_rc, mount_rc, retained, expected in (
                ('1', '0', True, 'rebuild: failed, pending retained'),
                ('0', '1', True, 'rebuild: mount failed, pending retained'),
                ('0', '0', True, 'rebuild: mounted; pending marker preserved')):
            pending.touch()
            result = subprocess.run(['sh', '-c', body, '_', str(self.module)],
                                    env=dict(self.env, REBUILD_RC=rebuild_rc, MOUNT_RC=mount_rc),
                                    text=True, capture_output=True, timeout=10)
            self.assertEqual(pending.exists(), retained, result.stdout)
            self.assertIn(expected, result.stdout)
            if rebuild_rc == '1' or mount_rc == '1':
                self.assertNotIn('rebuild: mounted', result.stdout)


if __name__ == '__main__':
    unittest.main()
