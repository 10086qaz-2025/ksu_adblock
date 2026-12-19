import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'


class HostsMatchStatusTest(unittest.TestCase):
    def test_equal_different_missing_and_cmp_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            data = root / 'data'
            data.mkdir()
            live = root / 'live'
            live.write_text('first\n')
            full = data / 'hosts.full'
            full.write_text('first\n')
            script = SOURCE.read_text()
            start = script.index('hosts_match_status() {')
            end = script.index('\nrollback_unsuspend()', start)
            fragment = script[start:end].replace('/system/etc/hosts', str(live))
            env = dict(os.environ, DATA=str(data))
            def run():
                return subprocess.check_output(['sh', '-c', fragment + '\nhosts_match_status'], env=env, text=True).strip()
            self.assertEqual(run(), 'hosts_match=1')
            full.write_text('other\n')
            self.assertEqual(run(), 'hosts_match=0')
            full.unlink()
            self.assertEqual(run(), 'hosts_match=unknown')
            full.write_text('other\n')
            bindir = root / 'bin'
            bindir.mkdir()
            cmd = bindir / 'cmp'
            cmd.write_text('#!/bin/sh\nexit 2\n')
            cmd.chmod(0o755)
            env['PATH'] = str(bindir) + ':' + os.environ['PATH']
            self.assertEqual(run(), 'hosts_match=unknown')


if __name__ == '__main__':
    unittest.main()
