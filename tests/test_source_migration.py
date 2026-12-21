import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1] / 'scripts/adblock.sh'


class SourceMigration(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.data = Path(self.temp.name)
        self.default = self.data / 'default'
        self.config = self.data / 'sources.conf'
        text = SOURCE.read_text()
        self.function = 'merge_sources() {' + text.split('merge_sources() {', 1)[1].split('\n}\n', 1)[0] + '\n}\n'

    def merge(self):
        return subprocess.run(['sh', '-c', self.function + 'merge_sources'], text=True, capture_output=True,
                              env=dict(os.environ, AWK='awk', DATA=str(self.data), DEF=str(self.default), CONF=str(self.config)))

    def test_legacy_switches_are_preserved_and_future_defaults_follow(self):
        self.default.write_text('one|1|New title|https://example.test\ntwo|1|Two|https://two.test\n')
        self.config.write_text('one|0|Old title|https://old.test\n')
        result = self.merge()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('one|0|New title|', self.config.read_text())
        self.assertIn('two|1|Two|', self.config.read_text())
        self.default.write_text('one|1|Again|https://example.test\ntwo|0|Two renamed|https://two.test\n')
        result = self.merge()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('one|0|Again|', self.config.read_text())
        self.assertIn('two|0|Two renamed|', self.config.read_text())

    def test_unknown_schema_does_not_overwrite(self):
        self.default.write_text('one|1|One|https://example.test\n')
        original = '#ksu-sources-schema=2\none|0|One|https://example.test\n'
        self.config.write_text(original)
        self.assertNotEqual(self.merge().returncode, 0)
        self.assertEqual(self.config.read_text(), original)
