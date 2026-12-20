import concurrent.futures
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


REPORT = Path(__file__).resolve().parents[1] / 'scripts' / 'report.sh'


class ReportOutputTest(unittest.TestCase):
    def test_exclusive_creation_and_caller_output(self):
        shells = [['sh']]
        if shutil.which('busybox'):
            shells.append(['busybox', 'ash'])
        for shell in shells:
            with self.subTest(shell=shell), tempfile.TemporaryDirectory(prefix='report test ') as tmp:
                root = Path(tmp)
                scripts = root / 'module' / 'scripts'
                scripts.mkdir(parents=True)
                download = root / 'download folder'
                download.mkdir()
                data = root / 'data'
                data.mkdir()
                script = scripts / 'report.sh'
                # Redirect the Android default only inside the isolated test copy.
                script.write_text(REPORT.read_text().replace('/sdcard/Download', str(download)))
                env = dict(os.environ, ADB_DATA=str(data))

                def run(*args):
                    return subprocess.run(shell + [str(script), *map(str, args)], env=env,
                                          capture_output=True, text=True, timeout=30)

                existing = root / 'existing file'
                existing.write_text('keep this')
                link = root / 'link'
                link.symlink_to(existing)
                dangling = root / 'dangling'
                dangling.symlink_to(root / 'absent')
                device_link = root / 'device link'
                device_link.symlink_to('/dev/null')
                for target in (existing, link, dangling, Path('/dev/null'), device_link,
                               root / 'missing dir' / 'file'):
                    result = run(target)
                    self.assertNotEqual(result.returncode, 0, (target, result.stdout, result.stderr))
                    self.assertFalse(result.stdout.startswith('/'))
                self.assertEqual(existing.read_text(), 'keep this')
                self.assertFalse((root / 'absent').exists())

                same = root / 'concurrent report.txt'
                with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                    results = list(pool.map(lambda _: run(same), range(2)))
                self.assertEqual(sum(r.returncode == 0 for r in results), 1)
                self.assertTrue(same.read_text().startswith('='))

                defaults = [run(), run()]
                paths = []
                for result in defaults:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    # Mirrors genReport: first line is path, then size=digitsKB.
                    lines = result.stdout.strip().split('\n')
                    path = lines[0].strip()
                    self.assertTrue(path.startswith('/'))
                    self.assertIsNotNone(re.search(r'size=(\d+)KB', result.stdout))
                    self.assertTrue(Path(path).is_file())
                    paths.append(path)
                self.assertNotEqual(*paths)


if __name__ == '__main__':
    unittest.main()
