import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DomainCheck(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.script = self.root / 'module/scripts/adblock.sh'
        self.script.parent.mkdir(parents=True)
        source = (ROOT / 'scripts/adblock.sh').read_text().replace('/data', str(self.root / 'shadow-data'))
        source = source.replace('/system', str(self.root / 'shadow-system'))
        self.script.write_text(source)
        self.data = self.root / 'state'
        self.hosts = self.root / 'hosts'
        self.hosts.write_text('0.0.0.0 ads.example\n')
        self.env = dict(os.environ, ADB_DATA=str(self.data), ADB_HOSTS=str(self.hosts))

    def check(self, domain):
        return subprocess.run(['sh', str(self.script), 'check', domain], env=self.env,
                              text=True, capture_output=True, timeout=20)

    def test_file_match_and_absence(self):
        self.assertEqual(self.check('ADS.EXAMPLE').stdout.strip(), 'BLOCKED')
        self.assertEqual(self.check('other.example').stdout.strip(), 'ALLOWED')

    def test_unavailable_file_and_invalid_domain_are_unknown(self):
        self.hosts.unlink()
        r = self.check('ads.example')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout.strip(), 'UNKNOWN')
        self.hosts.write_text('0.0.0.0 ads.example\n')
        r = self.check('a;echo bogus')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout.strip(), 'UNKNOWN')


if __name__ == '__main__':
    unittest.main()
