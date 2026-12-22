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

    def check(self, domain, action='check'):
        return subprocess.run(['sh', str(self.script), action, domain], env=self.env,
                              text=True, capture_output=True, timeout=20)

    def test_file_match_and_absence(self):
        self.assertEqual(self.check('ADS.EXAMPLE').stdout.strip(), 'BLOCKED')
        self.assertEqual(self.check('other.example').stdout.strip(), 'ALLOWED')

    def test_unavailable_file_and_invalid_domain_are_unknown(self):
        self.hosts.unlink()
        r = self.check('ads.example')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout.strip(), 'UNKNOWN')

    def test_saved_and_generated_does_not_mean_visible_to_android(self):
        self.data.mkdir()
        live = self.root / 'shadow-system/etc/hosts'
        live.parent.mkdir(parents=True)
        live.write_text('127.0.0.1 localhost\n0.0.0.0 old.example\n# 0.0.0.0 ads.example\n')
        full = self.data / 'hosts.full'
        full.write_text('0.0.0.0 ads.example\n')
        (self.data / 'blacklist.txt').write_text(' HTTPS://ADS.EXAMPLE.:443/path?q=x\r\n')
        snapshot = {p: p.read_bytes() for p in (live, full, *self.data.iterdir())}
        out = self.check('ADS.EXAMPLE', 'check-status')
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout, 'domain_check=v1\nblacklist=yes\ngenerated=blocked\nlive=absent\nend=1\n')
        self.assertCountEqual(self.data.iterdir(), [full, self.data / 'blacklist.txt'])
        for p, content in snapshot.items():
            self.assertEqual(p.read_bytes(), content)
        live.write_text('0.0.0.0 another.example ADS.EXAMPLE # comment\n10.0.0.1 ads.example\n')
        self.assertIn('\nlive=mixed\n', self.check('ads.example', 'check-status').stdout)
        live.unlink()
        self.assertIn('\nlive=unknown\n', self.check('ads.example', 'check-status').stdout)
        for invalid in ('-abc.example', 'x..example', 'example.', 'a.example\n', 'a.example/path'):
            self.assertEqual(self.check(invalid, 'check-status').returncode, 2)
        self.hosts.write_text('0.0.0.0 ads.example\n')
        r = self.check('a;echo bogus')
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout.strip(), 'UNKNOWN')


if __name__ == '__main__':
    unittest.main()
