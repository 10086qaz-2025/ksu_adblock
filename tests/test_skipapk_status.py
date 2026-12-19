#!/usr/bin/env python3
"""Isolated status/UI regression tests; never invokes Android commands."""
import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SERVICE = 'io.ksuadblock.skip/io.ksuadblock.skip.SkipService'


class StatusTests(unittest.TestCase):
    def test_status(self):
        cases = [
            ('package:other.app', 0, 'null', 0, '0', '0'),
            ('package:io.ksuadblock.skip', 0, SERVICE, 0, '1', '1'),
            ('package:io.ksuadblock.skip', 0, 'io.ksuadblock.skip/.SkipService', 0, '1', '1'),
            ('package:io.ksuadblock.skip', 0, 'other.app/.Svc:' + SERVICE + ':x.y/.Z', 0, '1', '1'),
            ('package:io.ksuadblock.skip', 0, SERVICE + 'Extra', 0, '1', '0'),
            ('package:io.ksuadblock.skip', 0, SERVICE + ':garbage', 0, '1', 'unknown'),
            ('package:io.ksuadblock.skip', 1, SERVICE, 0, 'unknown', '1'),
            ('', 0, '', 0, 'unknown', 'unknown'),
            ('package:io.ksuadblock.skip\nError', 0, 'null', 0, 'unknown', '0'),
            ('package:other.app', 0, 'null', 1, '0', 'unknown'),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            p = pathlib.Path(tmp)
            (p / 'scripts').mkdir()
            (p / 'bin').mkdir()
            text = (ROOT / 'scripts/skipapk.sh').read_text()
            for prefix in ('/data', '/system', '/sdcard', '/storage', '/proc'):
                text = text.replace(prefix, str(p / ('shadow-' + prefix[1:])))
            script = p / 'scripts/skipapk.sh'
            script.write_text(text)
            for name, body in [('pm', 'printf "%s\\n" "$PM_OUT"; exit "$PM_RC"'), ('settings', 'printf "%s\\n" "$SET_OUT"; exit "$SET_RC"')]:
                f = p / 'bin' / name
                f.write_text('#!/bin/sh\n' + body + '\n')
                f.chmod(0o755)
            for pm, prc, settings, src, installed, enabled in cases:
                with self.subTest(pm=pm, settings=settings, prc=prc, src=src):
                    env = dict(os.environ, PATH=str(p / 'bin') + ':' + os.environ['PATH'],
                               ADB_DATA=str(p / 'data'), ADB_EXT=str(p / 'external'),
                               PM_OUT=pm, PM_RC=str(prc), SET_OUT=settings, SET_RC=str(src))
                    result = subprocess.run(['sh', str(script), 'status'], env=env, text=True, capture_output=True, check=True)
                    values = dict(line.split('=', 1) for line in result.stdout.splitlines() if '=' in line)
                    self.assertEqual((values['installed'], values['enabled']), (installed, enabled))

            for pm, prc, settings, src, conflict in [
                ('package:other.app', 0, 'null', 0, '0'),
                ('package:other.app', 1, 'null', 0, 'unknown'),
                ('', 0, 'null', 0, 'unknown'),
                ('package:other.app', 0, '', 0, 'unknown'),
                ('package:other.app', 0, 'null', 1, 'unknown'),
                ('package:other.app\nError', 0, 'null', 0, 'unknown'),
                ('package:li.songe.gkd\nError', 0, 'null', 0, '1'),
                ('package:other.app', 1, 'other.app/.Service', 0, '1'),
                ('package:other.app', 0, 'broken:other.app/.Service', 0, '1'),
                ('package:other.app', 0, SERVICE, 0, '0'),
            ]:
                with self.subTest(conflict=conflict, pm=pm, settings=settings, prc=prc, src=src):
                    env = dict(os.environ, PATH=str(p / 'bin') + ':' + os.environ['PATH'], PM_OUT=pm, PM_RC=str(prc), SET_OUT=settings, SET_RC=str(src))
                    for action in ('detect', 'status'):
                        result = subprocess.run(['sh', str(script), action], env=env, text=True, capture_output=True, check=True)
                        values = dict(line.split('=', 1) for line in result.stdout.splitlines() if '=' in line)
                        self.assertEqual(values['conflict'], conflict)

    def test_ui(self):
        js = r'''
const fs=require('fs'), vm=require('vm'), assert=require('assert');
const source=fs.readFileSync(process.argv[1],'utf8');
const fn=source.slice(source.indexOf('async function apkRefresh(){'),source.indexOf("$('#apkInstall')&&",source.indexOf('async function apkRefresh(){')));
const elements={apkStat:{style:{}},apkToggle:{},apkSw:{style:{}}};
let response;
const ctx={APK:'apk', $:s=>elements[s.slice(1)], execR:async()=>{if(response instanceof Error)throw response;return response},kv:s=>Object.fromEntries(s.trim().split('\n').filter(Boolean).map(x=>x.split('=')))};
vm.createContext(ctx);vm.runInContext(fn,ctx);
(async()=>{for(const [r,disabled,expected] of [
 [{code:0,out:'installed=1\nenabled=1\nsync_error=1'},false,'规则同步失败'],
 [{code:0,out:'installed=0\nenabled=0'},true,'未安装'],
 [{code:1,out:'installed=0\nenabled=0'},true,'状态未知'],
 [{code:0,out:''},true,'状态未知'],
 [{code:0,out:'installed=1\nenabled=unknown'},true,'状态未知'],
 [{code:0,out:'installed=1\nenabled=1\nconflict=unknown'},false,'无法确认是否存在'],
 [new Error('failure'),true,'状态未知']]){
 response=r;await ctx.apkRefresh();assert.equal(elements.apkToggle.disabled,disabled);assert(elements.apkStat.textContent.includes(expected));
 if(expected==='状态未知')assert(!elements.apkStat.textContent.includes('无障碍未开启'));
}})().catch(e=>{console.error(e);process.exit(1)});
'''
        subprocess.run(['node', '-e', js, str(ROOT / 'webroot/index.html')], check=True)


if __name__ == '__main__':
    unittest.main()
