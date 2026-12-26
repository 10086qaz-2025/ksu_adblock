"""PID 记录恢复：缺文件/失效时只认命令行唯一的真实 worker，不误认、不误写。"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PidRecoveryTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.scripts = self.root / 'module' / 'scripts'
        self.scripts.mkdir(parents=True)
        self.data = self.root / 'data'
        self.data.mkdir()
        shutil.copy(ROOT / 'scripts' / 'daemon_lock.sh', self.scripts / 'daemon_lock.sh')
        self.children = []

    def tearDown(self):
        for child in self.children:
            child.terminate()
            child.wait(timeout=5)

    def start(self, name, body='sleep 30\n'):
        path = self.scripts / name
        path.write_text('#!/bin/sh\n' + body)
        child = subprocess.Popen(['sh', str(path)])
        self.children.append(child)
        time.sleep(.25)
        return child

    def call(self, code):
        env = dict(os.environ, DATA=str(self.data))
        return subprocess.run(['sh', '-c', '. "$1"\n' + code, 'test',
                               str(self.scripts / 'daemon_lock.sh')],
                              env={**env, 'SCRIPTS': str(self.scripts), 'DATA': str(self.data)},
                              capture_output=True, text=True, timeout=10)

    def test_finds_unique_worker_and_recovers_record(self):
        child = self.start('fgwatch.sh')
        result = self.call('p=$(daemon_pid_find "$SCRIPTS/fgwatch.sh") || exit 1\n'
                          'echo "p=$p"\ndaemon_pid_write "$DATA/fgwatch.pid" "$p" || exit 1\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f'p={child.pid}', result.stdout)
        self.assertEqual((self.data / 'fgwatch.pid').read_text().strip(), str(child.pid))

    def test_requires_daemon_argument(self):
        self.start('stats.sh')
        result = self.call('daemon_pid_find "$SCRIPTS/stats.sh" daemon')
        self.assertNotEqual(result.returncode, 0)
        result = self.call('daemon_pid_find "$SCRIPTS/stats.sh"')
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_ignores_same_name_but_other_path(self):
        # 另一个目录下的同名脚本不能当成我们的 worker
        other = self.root / 'other' / 'scripts'
        other.mkdir(parents=True)
        (other / 'guard.sh').write_text('#!/bin/sh\nsleep 30\n')
        child = subprocess.Popen(['sh', str(other / 'guard.sh')])
        self.children.append(child)
        time.sleep(.25)
        result = self.call('daemon_pid_find "$SCRIPTS/guard.sh"')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(child.pid), str(subprocess.run(['ps', '-eo', 'pid,args'],
                      capture_output=True, text=True).stdout))

    def test_parent_and_child_same_cmdline_count_once(self):
        path = self.scripts / 'fgwatch.sh'
        path.write_text('#!/bin/sh\nif [ -z "$NEST" ]; then NEST=1 sh "$0" & sleep 30; fi\n')
        parent = subprocess.Popen(['sh', str(path)])
        self.children.append(parent)
        time.sleep(.4)
        result = self.call('daemon_pid_find "$SCRIPTS/fgwatch.sh"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(parent.pid))

    def test_refuses_symlink_or_directory_target(self):
        self.start('fgwatch.sh')
        outside = self.root / 'outside'
        outside.write_text('keep\n')
        (self.data / 'fgwatch.pid').symlink_to(outside)
        result = self.call('p=$(daemon_pid_find "$SCRIPTS/fgwatch.sh") || exit 1\n'
                          'daemon_pid_write "$DATA/fgwatch.pid" "$p"')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(outside.read_text(), 'keep\n')
        (self.data / 'fgwatch.pid').unlink()
        (self.data / 'fgwatch.pid').mkdir()
        result = self.call('p=$(daemon_pid_find "$SCRIPTS/fgwatch.sh") || exit 1\n'
                          'daemon_pid_write "$DATA/fgwatch.pid" "$p"')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.data / 'fgwatch.pid').is_dir())

    def test_no_worker_means_unknown_not_guess(self):
        result = self.call('daemon_pid_find "$SCRIPTS/fgwatch.sh"')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout.strip(), '')


class ServicePidPreservationTest(unittest.TestCase):
    def test_keeps_live_removes_stale_and_preserves_odd_objects(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            data = root / 'data'
            data.mkdir()
            mod = root / 'module'
            scripts = mod / 'scripts'
            scripts.mkdir(parents=True)
            (scripts / 'guard.sh').write_text('#!/bin/sh\nsleep 30\n')
            live = subprocess.Popen(['sh', str(scripts / 'guard.sh')])
            self.addCleanup(lambda: (live.terminate(), live.wait(timeout=5)))
            time.sleep(.25)
            (data / 'guard.pid').write_text(str(live.pid) + '\n')
            (data / 'fgwatch.pid').write_text('999999\n')
            (data / 'stats.pid').write_text('not-a-pid\n')
            outside = root / 'outside'
            outside.write_text('user-owned\n')
            (data / 'learn.pid').symlink_to(outside)
            (data / 'observe.pid').mkdir()
            source = (ROOT / 'service.sh').read_text()
            # 只执行 PID 清理段：从标记注释到 ‘旧预约’ 注释之前。
            begin = source.index('# 旧版开机无条件删全部 PID 文件')
            end = source.index('# 旧预约可能属于仍在运行的 worker')
            program = ('#!/bin/sh\nDATA="%s"\nMODDIR="%s"\n' % (data, mod) + source[begin:end])
            script = root / 'cleanup.sh'
            script.write_text(program)
            result = subprocess.run(['sh', str(script)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((data / 'guard.pid').read_text().strip(), str(live.pid))
            self.assertFalse((data / 'fgwatch.pid').exists())
            self.assertFalse((data / 'stats.pid').exists())
            self.assertTrue((data / 'learn.pid').is_symlink())
            self.assertEqual(outside.read_text(), 'user-owned\n')
            self.assertTrue((data / 'observe.pid').is_dir())
            self.assertIsNone(live.poll(), '只读检查不应结束任何进程')


if __name__ == '__main__':
    unittest.main()
