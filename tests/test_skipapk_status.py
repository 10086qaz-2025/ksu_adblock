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
    def test_click_log_distinguishes_empty_and_failed_reads(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = pathlib.Path(tmp)
            ext = p / 'ext'
            ext.mkdir()
            fake = p / 'logcat'
            fake.write_text('#!/bin/sh\n[ "$LOG_FAIL" = 0 ] || exit 1\nprintf "%s\\n" "$LOG_TEXT"\n')
            fake.chmod(0o755)
            base = dict(os.environ, PATH=f'{p}:{os.environ["PATH"]}', ADB_EXT=str(ext), ADB_DATA=str(p / 'data'))
            def log(text='', fail='0'):
                return subprocess.run(['sh', str(ROOT / 'scripts/skipapk.sh'), 'log'],
                                      env=dict(base, LOG_TEXT=text, LOG_FAIL=fail), capture_output=True, text=True, timeout=8)
            msg = 'I/KsuSkip : 已点击 fixture.app 跳过'
            result = log('I/KsuSkip : 服务已连接\nW/KsuSkip : 错误\n' + msg)
            self.assertEqual((result.returncode, result.stdout.strip()), (0, msg))
            self.assertEqual(log('I/KsuSkip : 服务已连接').stdout, '')
            self.assertNotEqual(log(fail='1').returncode, 0)
            hits = ext / 'skip_hits.log'
            hits.write_text('')
            result = log(fail='1')
            self.assertEqual((result.returncode, result.stdout), (0, ''))
            hits.unlink()
            hits.symlink_to(fake)
            self.assertNotEqual(log().returncode, 0)

    def test_manual_sync_ui_does_not_reinstall_or_change_authorization(self):
        js = r'''
const fs=require('fs'),vm=require('vm'),assert=require('node:assert/strict');
const source=fs.readFileSync(process.argv[1],'utf8');
const start=source.indexOf("$('#apkSync')&&"),end=source.indexOf("$('#bApkLog')&&",start);
assert(start>=0&&end>start);
const button={},calls=[],messages=[];let response;
const ctx={$:()=>button,APK:'apk',busy:(_,fn)=>fn(),apkRefresh:async()=>{},toast:(s,t)=>messages.push([s,t]),execR:async c=>{calls.push(c);if(response instanceof Error)throw response;return response}};
vm.runInNewContext(source.slice(start,end),ctx);
(async()=>{for(const [value,tone] of [[{code:0,out:'synced\n'},'ok'],[{code:0,out:''},'warn'],[{code:1,out:'synced'},'warn'],[new Error('timeout'),'warn']]){
  response=value;calls.length=0;await button.onclick({currentTarget:button});assert.deepEqual(calls,['apk sync']);assert.equal(messages.at(-1)[1],tone);
}})().catch(e=>{console.error(e);process.exitCode=1});
'''
        subprocess.run(['node', '-e', js, str(ROOT / 'webroot/index.html')], check=True, timeout=10)

    def test_enable_checks_only_exact_target_and_does_not_rewrite_enabled_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = pathlib.Path(tmp)
            bin_dir = p / 'bin'
            bin_dir.mkdir()
            for name, code in {
                'pm': '[ "$*" = "list packages io.ksuadblock.skip" ] || exit 2\nprintf "%s\\n" "$PM_OUT"',
                'settings': '''case "$*" in
                  'get secure accessibility_enabled') printf '%s\n' "$FLAG" ;;
                  'get secure enabled_accessibility_services') printf '%s\n' "$SERVICE" ;;
                  *) echo "$*" >> "$WRITES"; exit 1 ;;
                esac''',
            }.items():
                f = bin_dir / name
                f.write_text('#!/bin/sh\n' + code + '\n')
                f.chmod(0o755)
            writes = p / 'writes'
            base = dict(os.environ, PATH=str(bin_dir) + ':' + os.environ['PATH'],
                        ADB_DATA=str(p / 'data'), ADB_EXT=str(p / 'external'),
                        WRITES=str(writes), SERVICE=SERVICE)
            for packages, flag, expected in [
                ('package:io.ksuadblock.skip', '1', 'enabled'),
                ('package:io.ksuadblock.skip.other', '1', 'notinstalled'),
                ('package:io.ksuadblock.skip\nError', '1', 'fail:package-query'),
                ('package:io.ksuadblock.skip', '', 'fail:accessibility-verify'),
            ]:
                with self.subTest(packages=packages, flag=flag):
                    result = subprocess.run(['sh', str(ROOT / 'scripts/skipapk.sh'), 'enable'],
                                            env=dict(base, PM_OUT=packages, FLAG=flag),
                                            capture_output=True, text=True, timeout=5)
                    self.assertEqual(result.stdout.strip(), expected)
                    self.assertEqual(result.returncode == 0, expected == 'enabled')
                    self.assertFalse(writes.exists())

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
                        if action == 'status' and pm.startswith('package:li.songe.gkd'):
                            self.assertEqual((values['other_accessibility'], values['gkd_installed']), ('0', '1'))
                        if action == 'status' and settings == 'other.app/.Service':
                            self.assertEqual((values['other_accessibility'], values['gkd_installed']), ('1', 'unknown'))

    def test_ui(self):
        js = r'''
const fs=require('fs'), vm=require('vm'), assert=require('assert');
const source=fs.readFileSync(process.argv[1],'utf8');
const fn=source.slice(source.indexOf('async function apkRefresh(){'),source.indexOf("$('#apkInstall')&&",source.indexOf('async function apkRefresh(){')));
const elements={apkStat:{style:{}}};
let response;
const ctx={APK:'apk', $:s=>elements[s.slice(1)], execR:async()=>{if(response instanceof Error)throw response;return response},kv:s=>Object.fromEntries(s.trim().split('\n').filter(Boolean).map(x=>x.split('=')))};
vm.createContext(ctx);vm.runInContext(fn,ctx);
(async()=>{for(const [r,expected] of [
 [{code:0,out:'installed=1\nenabled=1\nsync_error=1'},'规则同步失败'],
 [{code:0,out:'installed=0\nenabled=0'},'未安装'],
 [{code:1,out:'installed=0\nenabled=0'},'状态未知'],
 [{code:0,out:''},'状态未知'],
 [{code:0,out:'installed=1\nenabled=unknown'},'没查到授权状态'],
 [{code:0,out:'installed=1\nenabled=1\nconflict=unknown'},'不代表有冲突'],
 [{code:0,out:'installed=1\nenabled=1\nconflict=1\nother_accessibility=0\ngkd_installed=1'},'仅安装不代表开启'],
 [{code:0,out:'installed=1\nenabled=1\nconflict=1\nother_accessibility=1\ngkd_installed=0'},'另有无障碍服务已开启'],
 [new Error('failure'),'状态未知']]){
  response=r;await ctx.apkRefresh();assert(elements.apkStat.textContent.includes(expected),elements.apkStat.textContent);
 if(expected==='状态未知')assert(!elements.apkStat.textContent.includes('无障碍未开启'));
}})().catch(e=>{console.error(e);process.exit(1)});
'''
        subprocess.run(['node', '-e', js, str(ROOT / 'webroot/index.html')], check=True)


if __name__ == '__main__':
    unittest.main()
