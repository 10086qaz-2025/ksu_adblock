import os
import base64
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

REPORT = Path(__file__).resolve().parents[1] / 'scripts' / 'report.sh'


class ReportUiLogTest(unittest.TestCase):
    def test_latest_completed_ui_log_is_anonymized(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            scripts = root / 'module/scripts'
            scripts.mkdir(parents=True)
            shutil.copyfile(REPORT, scripts / 'report.sh')
            data = root / 'data'
            data.mkdir()
            old = data / 'update-ui-old.log'
            new = data / 'update-ui-new.log'
            old.write_text('mount-failed\nUPDATE_EXIT=1\n')
            new.write_text('secret.example\nDONE\nUPDATE_EXIT=0\n')
            os.utime(old, (100, 100))
            os.utime(new, (200, 200))
            out = root / 'report.txt'
            subprocess.run(['sh', str(scripts / 'report.sh'), str(out)],
                           env=dict(os.environ, ADB_DATA=str(data)),
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True, timeout=20)
            text = out.read_text()
            self.assertIn('退出码=0 完成标记=有 挂载失败标记=无', text)
            self.assertNotIn('secret.example', text)

    def test_fixed_ui_event_codes_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            scripts = root / 'module/scripts'
            scripts.mkdir(parents=True)
            shutil.copyfile(REPORT, scripts / 'report.sh')
            data = root / 'data'
            data.mkdir()
            def run(name, text, state='available'):
                out = root / name
                env = dict(os.environ, ADB_DATA=str(data), UI_DIAG_STATE=state,
                           UI_DIAG_B64=base64.b64encode(text.encode()).decode())
                subprocess.run(['sh', str(scripts / 'report.sh'), str(out)], env=env,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True, timeout=20)
                return out.read_text()
            prefix = '2026-12-20T01:44:20.000Z\t'
            text = run('good.txt', prefix + 'ACTION\tupdate:attention\n' + prefix + 'TOAST\tdynamic_hidden\n' + prefix + 'TOAST\tmount_unfinished')
            self.assertIn('更新：已返回但需关注', text)
            self.assertIn('提示：动态提示已隐藏', text)
            self.assertIn('提示：挂载未完成，请核查挂载归属', text)
            bad = run('bad.txt', prefix + 'TOAST\tsecret.example')
            self.assertIn('操作记录格式无效，未附带', bad)
            self.assertNotIn('secret.example', bad)
            undecided = run('undecided.txt', '', state='not_decided')
            self.assertIn('尚未选择是否开启，未记录', undecided)


if __name__ == '__main__':
    unittest.main()
