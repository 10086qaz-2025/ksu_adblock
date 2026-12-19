import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPORT = Path(__file__).resolve().parents[1] / 'scripts' / 'report.sh'


class ReportBrandTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'scripts').mkdir()
        (self.root / 'data').mkdir()
        (self.root / 'bin').mkdir()
        shutil.copy(REPORT, self.root / 'scripts' / 'report.sh')
        self.mock('getprop', '''case "$1" in
ro.miui.ui.version.name) [ "$FAIL_PROP" != miui ] || exit 1; printf '%s' "$MIUI";;
ro.product.brand) [ "$FAIL_PROP" != brand ] || exit 1; printf '%s' "$BRAND";;
ro.product.manufacturer) [ "$FAIL_PROP" != manufacturer ] || exit 1; printf '%s' "$MANUFACTURER";;
esac''')
        for cmd in ('chattr', 'pm', 'getenforce'):
            self.mock(cmd, 'exit 1')
        (self.root / 'scripts' / 'adblock.sh').write_text(
            '#!/bin/sh\n[ "$1" = sources ] || exit 99\nprintf "%s" "$SOURCE_OUTPUT"\nexit "${SOURCE_EXIT:-0}"\n')

    def mock(self, name, body):
        p = self.root / 'bin' / name
        p.write_text('#!/bin/sh\n' + body + '\n')
        p.chmod(0o755)

    def report(self, **values):
        env = os.environ.copy()
        env.update(PATH=str(self.root / 'bin') + os.pathsep + env['PATH'],
                   ADB_DATA=str(self.root / 'data'), MIUI='', BRAND='',
                   MANUFACTURER='', FAIL_PROP='', SOURCE_OUTPUT='', SOURCE_EXIT='0')
        env.update(values)
        out = self.root / 'result.txt'
        subprocess.run(['sh', str(self.root / 'scripts' / 'report.sh'), str(out)],
                       env=env, check=True, capture_output=True)
        return out.read_text()

    def test_mapping(self):
        for attrs, brand in [({'MIUI': 'V1', 'BRAND': 'honor'}, 'xiaomi'),
                             ({'BRAND': 'POCO'}, 'xiaomi'),
                             ({'BRAND': 'honor'}, 'huawei'),
                             ({'BRAND': 'oneplus'}, 'oppo'),
                             ({'BRAND': 'iQOO'}, 'vivo'),
                             ({'MANUFACTURER': 'Samsung Electronics'}, 'samsung')]:
            with self.subTest(attrs=attrs):
                text = self.report(**attrs, SOURCE_OUTPUT=f'{brand}|1|secret|7|https://secret.test')
                self.assertIn(f'检测品牌ID = {brand}', text)
                self.assertIn('该品牌规则开关 = 1', text)
                self.assertNotIn('secret', text)

    def test_unknown_and_duplicate(self):
        for source, status, expected in [('', '0', '未知'),
                ('xiaomi|0|a|1\nxiaomi|0|b|2', '0', '未知'),
                ('xiaomi|0|a|1', '1', '未知'),
                ('xiaomi|x|a|1', '0', '未知'),
                ('xiaomi|0|a|1', '0', '0')]:
            with self.subTest(source=source, status=status):
                text = self.report(BRAND='xiaomi', SOURCE_OUTPUT=source, SOURCE_EXIT=status)
                self.assertIn('该品牌规则开关 = ' + expected, text)
        text = self.report(BRAND='xiaomi', FAIL_PROP='miui', SOURCE_OUTPUT='xiaomi|0|a|1')
        self.assertIn('检测品牌ID = 未知', text)
        self.assertIn('该品牌规则开关 = 未知', text)
        self.assertIn('不能证明升级前后变化或实际网络效果', text)

    def test_private_content(self):
        (self.root / 'data' / 'whitelist.txt').write_text('private-domain.example\n')
        text = self.report(BRAND='redmi', SOURCE_OUTPUT=(
            'xiaomi|1|private-brand-name|8|https://private-brand.example\n'
            'custom_1|1|private-custom-name|4|https://private-custom.example'))
        for secret in ('private-brand-name', 'private-brand.example',
                       'private-custom-name', 'private-custom.example', 'private-domain.example'):
            self.assertNotIn(secret, text)

    def test_legacy_force_count_and_privacy(self):
        force = self.root / 'data' / 'force_block.txt'
        self.assertIn('命中条数 = 0', self.report())
        domains = ['flash.sec.miui.com', 'api.sec.miui.com',
                   'srv.sec.miui.com', 'data.sec.miui.com']
        force.write_text('\n'.join([domains[0], domains[0],
                                    '0.0.0.0 ' + domains[1],
                                    '||' + domains[2] + '^',
                                    '+.' + domains[3],
                                    'private-custom.example']) + '\n')
        text = self.report()
        self.assertIn('命中条数 = 4', text)
        self.assertIn('不代表实际拦截', text)
        for secret in domains + ['private-custom.example']:
            self.assertNotIn(secret, text)
        force.unlink()
        force.mkdir()
        self.assertIn('命中条数 = 未知', self.report())
        force.rmdir()
        force.symlink_to(self.root / 'missing')
        self.assertIn('命中条数 = 未知', self.report())
        force.unlink()
        force.write_text(domains[0] + '\n')
        self.mock('awk', 'echo 0; exit 1')
        self.assertIn('命中条数 = 未知', self.report())


if __name__ == '__main__':
    unittest.main()
