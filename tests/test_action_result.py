import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class ActionResultTest(unittest.TestCase):
    def test_update_failure_is_not_reported_as_success(self):
        with tempfile.TemporaryDirectory() as temp:
            mod = pathlib.Path(temp) / 'ksu_adblock'
            (mod / 'scripts').mkdir(parents=True)
            action = mod / 'action.sh'
            action.write_text((ROOT / 'action.sh').read_text())
            script = mod / 'scripts/adblock.sh'
            for code in (0, 7):
                script.write_text('exit ' + str(code) + '\n')
                result = subprocess.run(['sh', str(action)], capture_output=True, text=True)
                self.assertEqual(result.returncode, code)
                self.assertIn('更新未完成' if code else '更新命令已完成', result.stdout)
                self.assertNotIn('当前生效：', result.stdout)
