import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class StatsStatusTest(unittest.TestCase):
    def test_live_daemon_does_not_prove_iptables_capability(self):
        with tempfile.TemporaryDirectory() as t:
            root = Path(t)
            scripts = root / 'module' / 'scripts'
            scripts.mkdir(parents=True)
            for name in ('stats.sh', 'powerlib.sh'):
                text = (ROOT / 'scripts' / name).read_text()
                # Do not inspect Android paths even when running on a device.
                text = text.replace('/data/adb/', str(root / 'shadow') + '/')
                (scripts / name).write_text(text)
            data = root / 'data'
            data.mkdir()
            fake = root / 'bin'
            fake.mkdir()
            iptables = fake / 'iptables'
            iptables.write_text('#!/bin/sh\nexit "${IPT_RC:-1}"\n')
            iptables.chmod(0o755)
            proc = subprocess.Popen(['bash', '-c', 'exec -a /tmp/module/scripts/stats.sh sleep 30'])
            try:
                deadline = time.monotonic() + 2
                while time.monotonic() < deadline and b'/stats.sh' not in Path(f'/proc/{proc.pid}/cmdline').read_bytes():
                    time.sleep(0.01)
                (data / 'stats.pid').write_text(str(proc.pid) + '\n')
                env = dict(os.environ, ADB_DATA=str(data), PATH=str(fake) + ':' + os.environ['PATH'])
                for status, expected in [('1', 'ipt=unknown'), ('0', 'ipt=1')]:
                    result = subprocess.run(['sh', str(scripts / 'stats.sh'), 'status'],
                                            env=dict(env, IPT_RC=status), text=True,
                                            capture_output=True, check=True, timeout=10)
                    self.assertIn('running=1', result.stdout)
                    self.assertIn(expected, result.stdout)
            finally:
                proc.terminate()
                proc.wait(timeout=5)


if __name__ == '__main__':
    unittest.main()
