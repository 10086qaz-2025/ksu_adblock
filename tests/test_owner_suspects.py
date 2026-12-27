import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'scripts' / 'adblock.sh'


class OwnerSuspects(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.script = self.root / 'module/scripts/adblock.sh'
        self.script.parent.mkdir(parents=True)
        text = SCRIPT.read_text().replace('/data', str(self.root / 'shadow-data'))
        text = text.replace('/system', str(self.root / 'shadow-system'))
        for suffix in ('/proc/self/mountinfo',):
            text = text.replace(suffix, str(self.root / 'mountinfo'))
        (self.root / 'mountinfo').write_text('1 0 0:1 / / rw - tmpfs tmpfs rw\n')
        self.script.write_text(text)
        # suspects 通过模块目录的 observe.sh 读取观察数据；复制一份进入影子环境。
        import shutil
        shutil.copyfile(ROOT / 'scripts' / 'observe.sh', self.script.parent / 'observe.sh')
        (self.script.parent.parent / 'rules').mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / 'rules' / 'domain_owner.txt', self.script.parent.parent / 'rules' / 'domain_owner.txt')
        self.data = self.root / 'shadow-data/adb/ksu_adblock'
        self.data.mkdir(parents=True)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.environ['PATH'],
                        ADB_DATA=str(self.data), ADB_NO_MOUNT='1')

    def run_cmd(self, *args):
        return subprocess.run(['sh', str(self.script), *args], env=self.env,
                              text=True, capture_output=True, timeout=30)

    def test_owner_suffix_match_and_unknown(self):
        (self.script.parent.parent / 'rules').mkdir(parents=True, exist_ok=True)
        (self.script.parent.parent / 'rules' / 'domain_owner.txt').write_text(
            'gdt.qq.com\t腾讯 广告\nqq.com\t腾讯\n')
        out = self.run_cmd('owner', 'a.gdt.qq.com')
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn('domain=a.gdt.qq.com', out.stdout)
        self.assertIn('owner=腾讯 广告', out.stdout)
        out = self.run_cmd('owner', 'unknown.example')
        self.assertIn('owner=unknown', out.stdout)

    def test_owner_rejects_bad_domain(self):
        out = self.run_cmd('owner', 'bad;domain')
        self.assertNotEqual(out.returncode, 0)
        self.assertIn('owner=unknown', out.stdout)

    def test_suspects_uses_observe_top_and_marks_owner(self):
        (self.script.parent.parent / 'rules').mkdir(parents=True, exist_ok=True)
        (self.script.parent.parent / 'rules' / 'domain_owner.txt').write_text(
            'gdt.qq.com\t腾讯 广告\n')
        (self.data / 'observe.json').write_text(
            '{"items":[{"domain":"a.gdt.qq.com","rule_blocked":false},'
            '{"domain":"normal.example","rule_blocked":false},'
            '{"domain":"blocked.example","rule_blocked":true}]}')
        out = self.run_cmd('suspects', '10')
        self.assertEqual(out.returncode, 0, out.stderr)
        lines = [l for l in out.stdout.splitlines() if l]
        self.assertTrue(any(l.startswith('a.gdt.qq.com|0|') and '腾讯 广告' in l for l in lines), lines)
        self.assertTrue(any(l.startswith('normal.example|0|') and l.endswith('|unknown') for l in lines), lines)

    def test_suspects_empty_observe_returns_nothing(self):
        out = self.run_cmd('suspects', '10')
        self.assertEqual(out.returncode, 0)
        self.assertEqual(out.stdout.strip(), '')


if __name__ == '__main__':
    unittest.main()
