import pathlib
import shutil
import subprocess
import tempfile
import time
import unittest


SPAWN = pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'spawn.sh'


class SpawnPreflightTest(unittest.TestCase):
    def run_spawn(self, *args):
        return subprocess.run(['sh', str(SPAWN), *map(str, args)],
                              capture_output=True, text=True, timeout=5)

    def test_missing_command_does_not_touch_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = pathlib.Path(tmp) / 'log'
            log.write_text('keep\n')
            result = self.run_spawn(log, 'missing-spawn-test-command-xyz')
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn('started', result.stdout)
            self.assertEqual(log.read_text(), 'keep\n')

    def test_unopenable_log_is_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = self.run_spawn(pathlib.Path(tmp) / 'missing' / 'log', 'sh', '-c', ':')
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn('started', result.stdout)

    def test_symlink_target_is_not_truncated(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = pathlib.Path(tmp) / 'target'
            target.write_text('keep\n')
            link = pathlib.Path(tmp) / 'log'
            link.symlink_to(target)
            result = self.run_spawn(link, 'sh', '-c', ':')
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_text(), 'keep\n')

    def test_missing_arguments_fail(self):
        self.assertNotEqual(self.run_spawn().returncode, 0)

    @unittest.skipUnless(shutil.which('busybox'), 'busybox unavailable')
    def test_busybox_shell_finds_external_sh_worker(self):
        with tempfile.TemporaryDirectory() as tmp:
            marker = pathlib.Path(tmp) / 'worker-ran'
            result = subprocess.run(
                ['busybox', 'sh', str(SPAWN), str(pathlib.Path(tmp) / 'log'),
                 'sh', '-c', 'printf ok > "$1"', '_', str(marker)],
                capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertEqual(marker.read_text(), 'ok')

    def test_success_is_submitted_and_output_is_appended(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = pathlib.Path(tmp) / 'log'
            log.write_text('old\n')
            result = self.run_spawn(log, 'sh', '-c', 'printf "worker-entry\\n"')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), 'submitted')
            deadline = time.monotonic() + 2
            while 'worker-entry' not in log.read_text() and time.monotonic() < deadline:
                time.sleep(.02)
            self.assertEqual(log.read_text(), 'old\nworker-entry\n')


if __name__ == '__main__':
    unittest.main()
