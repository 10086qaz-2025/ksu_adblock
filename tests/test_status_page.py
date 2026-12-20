import pathlib
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = ROOT / "dev/skipapk/src/io/ksuadblock/skip"


class StatusPageTest(unittest.TestCase):
    def test_external_directory_null_uses_service_fallback(self):
        activity = (SOURCE / "MainActivity.java").read_text(encoding="utf-8")
        service = (SOURCE / "SkipService.java").read_text(encoding="utf-8")
        fallback = 'if (ext == null) ext = new File("/sdcard/Android/data/io.ksuadblock.skip/files");'
        self.assertIn(fallback, activity)
        self.assertIn(fallback, service)
        self.assertLess(activity.index(fallback), activity.index('new File(ext, "skip_rules.txt")'))

    def test_unobservable_files_are_unknown(self):
        activity = (SOURCE / "MainActivity.java").read_text(encoding="utf-8")
        self.assertIn('file.exists() ? Boolean.TRUE : null', activity)
        self.assertIn('catch (SecurityException e) { return null; }', activity)
        self.assertNotIn('rf.length()', activity)


if __name__ == "__main__":
    unittest.main()
