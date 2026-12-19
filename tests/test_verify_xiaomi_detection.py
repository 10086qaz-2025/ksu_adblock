#!/usr/bin/env python3
"""Run verify.sh against fake Android commands and paths, never the device."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class VerifyXiaomiDetection(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.scripts = self.root / 'module' / 'scripts'
        self.scripts.mkdir(parents=True)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.data = self.root / 'data'
        self.data.mkdir()
        source = (ROOT / 'scripts' / 'verify.sh').read_text()
        # Rebase every Android absolute path before any execution.
        for path in ('/data', '/system', '/sdcard', '/storage', '/proc'):
            source = source.replace(path + '/', str(self.root) + path + '/')
        self.verify = self.scripts / 'verify.sh'
        self.verify.write_text(source)
        (self.scripts / 'system.sh').write_text(
            '#!/bin/sh\nprintf "%s\\n" "$FIXTURE"\n')
        mocks = {
            'getprop': 'case "$1" in ro.product.brand) echo Redmi;; ro.product.manufacturer) echo Xiaomi;; ro.mi.os.version.name) echo OS4;; esac',
            'dumpsys': 'if [ "$DUMP_OK" = 1 ]; then printf "  Package [com.miui.securitycenter]\\n  User 0:\\n"; else exit 1; fi',
            'pm': 'exit 1',
            'settings': 'exit 1',
            'chattr': 'exit 1',
        }
        for name, body in mocks.items():
            executable = self.bin / name
            executable.write_text('#!/bin/sh\n' + body + '\n')
            executable.chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.environ['PATH'],
                        ADB_DATA=str(self.data))

    def run_verify(self, dump_ok='1', present=0, disabled=0, unknown=0, off=3):
        fixture = (f'miui=1\nsysad_off={off}\nsysad_total=4\nanalytics=enabled\n'
                   f'xsof_present={present}\nxsof_disabled={disabled}\n'
                   f'xsof_unknown={unknown}')
        result = subprocess.run(['sh', str(self.verify)], check=True, text=True,
                                capture_output=True,
                                env=dict(self.env, FIXTURE=fixture, DUMP_OK=dump_ok))
        self.assertNotIn('非小米 HyperOS', result.stdout)
        if off == 3:
            self.assertIn('部分完成：3/4', result.stdout)
        return result.stdout

    def test_component_not_found_on_redmi(self):
        output = self.run_verify()
        self.assertIn('查询结果中未找到目标组件', output)
        self.assertIn('品牌属性显示小米系，检测到 HyperOS 属性', output)

    def test_query_failure_is_unknown(self):
        self.assertIn('查询失败或结果不明', self.run_verify(dump_ok='0'))

    def test_disabled_component(self):
        self.assertIn('XSOF 涉诈检测组件已停用',
                      self.run_verify(present=1, disabled=1, off=4))

    def test_unknown_component(self):
        self.assertIn('XSOF 组件有 1 项状态未知',
                      self.run_verify(present=1, unknown=1))


if __name__ == '__main__':
    unittest.main()
