import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('module_pack', ROOT / 'pack.py')
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)


class VersionTest(unittest.TestCase):
    def test_chinese_display_uses_existing_ascii_release_pattern(self):
        self.assertEqual(pack.release_id('v3.9.115 测试版'), 'v3.9.115-test')
        self.assertEqual(pack.release_id('v3.9.108'), 'v3.9.108')
        self.assertEqual(pack.release_id('v3.9.114-test'), 'v3.9.114-test')
        self.assertEqual(pack.read_version(), 'v3.9.157 测试版')


if __name__ == '__main__':
    unittest.main()
