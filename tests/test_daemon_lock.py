import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

LOCK = Path(__file__).resolve().parents[1] / 'scripts/daemon_lock.sh'


class DaemonLock(unittest.TestCase):
    @unittest.skipUnless(shutil.which('mksh'), 'mksh not installed')
    def test_mksh_passes_lock_description_to_flock(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, DATA=tmp, LOCK=str(LOCK))
            cmd = '''. "$LOCK"; daemon_claim guard || exit 1
mksh -c '. "$LOCK"; ! daemon_claim guard'
'''
            result = subprocess.run(['mksh','-c',cmd], env=env, capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_one_owner_then_release_after_exit(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, DATA=tmp, LOCK=str(LOCK))
            cmd = '. "$LOCK"; daemon_claim guard || exit 7; echo acquired; read x'
            first = subprocess.Popen(['sh', '-c', cmd], env=env, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                self.assertEqual(first.stdout.readline().strip(), 'acquired')
                second = subprocess.run(['sh', '-c', cmd], env=env, input='\n', text=True,
                                        capture_output=True, timeout=5)
                self.assertEqual(second.returncode, 7)
                first.communicate('\n', timeout=5)
                third = subprocess.run(['sh', '-c', cmd], env=env, input='\n', text=True,
                                       capture_output=True, timeout=5)
                self.assertEqual(third.returncode, 0, third.stderr)
            finally:
                if first.poll() is None:
                    first.kill()
                    first.communicate(timeout=5)

    def test_sleep_child_does_not_keep_guard_lock_after_parent_exit(self):
        power = LOCK.parent / 'powerlib.sh'
        with tempfile.TemporaryDirectory() as tmp:
            sleeper = Path(tmp) / 'sleep'
            sleeper.write_text('#!/bin/sh\n[ ! -e /proc/$$/fd/9 ] || exit 3\necho ready\nexec /bin/sleep 1\n')
            sleeper.chmod(0o755)
            env = dict(os.environ, DATA=tmp, LOCK=str(LOCK), POWER=str(power), PATH=tmp + ':' + os.environ['PATH'])
            cmd = '. "$LOCK"; . "$POWER"; daemon_claim guard || exit 7; nap_i 2'
            first = subprocess.Popen(['sh', '-c', cmd], env=env, text=True, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL)
            try:
                self.assertEqual(first.stdout.readline().strip(), 'ready')
                first.kill()
                first.wait(timeout=5)
                second = subprocess.run(['sh', '-c', '. "$LOCK"; daemon_claim guard'],
                                        env=env, text=True, capture_output=True, timeout=5)
                self.assertEqual(second.returncode, 0, second.stderr)
            finally:
                if first.poll() is None:
                    first.kill()
                    first.wait(timeout=5)
                first.stdout.close()
