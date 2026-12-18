#!/usr/bin/env python3
"""测试 XML 识别；所有文件和模块副本只在临时目录。"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from xml.sax.saxutils import quoteattr

ROOT = Path(__file__).resolve().parents[1]


class SkipFindTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.module = self.root / 'module'
        (self.module / 'scripts').mkdir(parents=True)
        for name in ('skip.sh', 'powerlib.sh'):
            shutil.copy(ROOT / 'scripts' / name, self.module / 'scripts' / name)
        self.env = dict(os.environ, ADB_DATA=str(self.root / 'state'))

    def find(self, text='', desc='', rid='', clickable=True, enabled=True, extra=''):
        xml = self.root / 'ui.xml'
        xml.write_text('<hierarchy><node package="com.example.app" bounds="[0,0][1000,2000]">'
                       '<node package="com.example.app" bounds="[800,20][980,120]" '
                       'text=%s content-desc=%s resource-id=%s clickable="%s" enabled="%s"/>'
                       '</node></hierarchy>' % (quoteattr(text), quoteattr(desc), quoteattr(rid),
                                                 str(clickable).lower(), str(enabled).lower()))
        r = subprocess.run(['sh', str(self.module / 'scripts/skip.sh'), 'find',
                            str(xml), 'com.example.app', extra],
                           text=True, capture_output=True, env=self.env, check=True)
        return r.stdout.strip()

    def test_explicit_ad_labels_are_detected(self):
        self.assertTrue(self.find(text='跳过广告'))
        self.assertTrue(self.find(desc='Skip Ad 5s'))
        self.assertTrue(self.find(text='关闭广告', extra='关闭广告'))

    def test_unsafe_and_unrelated_nodes_are_ignored(self):
        for attrs in ({'text':'跳过登录'}, {'text':'跳过'}, {'rid':'com.example:id/skip'},
                      {'text':'跳过广告并支付'}, {'text':'跳过广告', 'desc':'购买'},
                      {'text':'跳过广告', 'clickable':False}, {'text':'跳过广告', 'enabled':False},
                      {'text':'关闭广告领取优惠', 'extra':'关闭广告'}):
            with self.subTest(attrs=attrs):
                self.assertEqual(self.find(**attrs), '')


if __name__ == '__main__':
    unittest.main()
