import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SafeDefaults(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='safe-defaults-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        shutil.copytree(ROOT / 'rules', self.mod / 'rules')
        src = (ROOT / 'scripts/adblock.sh').read_text()
        for prefix in ('/data', '/system', '/sdcard', '/storage'):
            src = src.replace(prefix, str(self.root / ('shadow-' + prefix[1:])))
        self.script = self.mod / 'scripts/adblock.sh'
        self.script.write_text(src)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.env = dict(os.environ, ADB_DATA=str(self.data), ADB_HOSTS=str(self.root / 'hosts'), ADB_NO_MOUNT='1')

    def sources(self):
        r = subprocess.run(['sh', str(self.script), 'sources'], env=self.env,
                           capture_output=True, text=True, timeout=40)
        self.assertEqual(r.returncode, 0, r.stderr)
        return {v[0]: v[1] for line in r.stdout.splitlines() if len(v := line.split('|')) >= 2}

    def test_new_install_does_not_enable_sensitive_sources_or_forced_entries(self):
        states = self.sources()
        self.assertEqual(states['xsof'], '0')
        self.assertEqual(states['monitor'], '0')
        self.assertEqual((self.data / 'force_block.txt').read_text(), '')

    def test_existing_user_choices_are_not_reset(self):
        (self.data / 'sources.conf').write_text('xsof|1|old|builtin:rules/xsof.txt\nmonitor|1|old|builtin:rules/monitor.txt\n')
        (self.data / 'force_block.txt').write_text('custom.example\n')
        states = self.sources()
        self.assertEqual(states['xsof'], '1')
        self.assertEqual(states['monitor'], '1')
        self.assertEqual((self.data / 'force_block.txt').read_text(), 'custom.example\n')


if __name__ == '__main__':
    unittest.main()
