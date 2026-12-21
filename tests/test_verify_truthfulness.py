import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1]


class VerifyTruthfulness(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.mod = self.root / 'module'
        (self.mod / 'scripts').mkdir(parents=True)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.hosts = self.root / 'hosts'
        script = (SOURCE / 'scripts/verify.sh').read_text()
        script = script.replace('/system/etc/hosts', str(self.hosts))
        # Prevent even incidental real Android paths from being inspected.
        script = script.replace('/data/', str(self.root / 'shadow-data') + '/')
        (self.mod / 'scripts/verify.sh').write_text(script)
        (self.mod / 'scripts/firewall.sh').write_text((SOURCE / 'scripts/firewall.sh').read_text())
        for name in ('adblock', 'splash', 'pathlock', 'stats'):
            (self.mod / f'scripts/{name}.sh').write_text('#!/bin/sh\nexit 1\n')
        for name, body in {
            'chattr': '[ "$CHATTR_MODE" = fail ] && exit 1\n[ "$CHATTR_MODE" = unmarkfail ] && [ "$1" = -i ] && exit 1\nexit 0',
            'iptables': 'echo called >> "$CALLS"; echo "-A OUTPUT -j REJECT"',
            'ip6tables': 'echo called >> "$CALLS"; exit 0',
            'rm': '[ "$CHATTR_MODE" = cleanfail ] && exit 1\nexec /bin/rm "$@"',
        }.items():
            f = self.bin / name
            f.write_text('#!/bin/sh\n' + body + '\n')
            f.chmod(0o755)

    def run_verify(self, mode='ok'):
        env = dict(os.environ, ADB_DATA=str(self.data), CHATTR_MODE=mode,
                   CALLS=str(self.root / 'calls'), PATH=str(self.bin) + ':' + os.environ['PATH'])
        return subprocess.run(['sh', str(self.mod / 'scripts/verify.sh')],
                              env=env, text=True, capture_output=True, check=True).stdout

    def test_other_module_and_firewall(self):
        self.hosts.write_text('# other\n' + ''.join('0.0.0.0 domain%d.test\n' % i for i in range(1100)))
        out = self.run_verify()
        self.assertIn('没有本模块标记', out)
        self.assertNotIn('当前 hosts 带本模块标记', out)
        self.assertIn('未进行 DNS 解析', out)
        self.assertIn('新版防火墙启停或双栈状态未确认', out)
        self.assertFalse((self.root / 'calls').exists())
        self.assertNotIn('不会影响装 APK', out)

    def test_managed_firewall_and_legacy_artifacts_are_reported_separately(self):
        status = self.mod / 'scripts/firewall_managed.sh'
        status.write_text("printf 'desired=on\\nipv4=on\\nipv6=on\\n'\n")
        (self.data / 'firewall.enable').touch()
        out = self.run_verify()
        self.assertIn('新版 IPv4／IPv6 规则均已读回', out)
        self.assertIn('未验证实际出站流量', out)
        self.assertIn('有旧版启用标记或备份', out)
        status.write_text("printf 'desired=on\\nipv4=on\\nipv6=unknown\\n'\n")
        out = self.run_verify()
        self.assertNotIn('规则均已读回', out)
        self.assertIn('新版防火墙启停或双栈状态未确认', out)

    def test_missing_empty_and_marked_hosts(self):
        out = self.run_verify()
        self.assertIn('当前 hosts 不可读', out)
        self.assertNotIn('当前 hosts 带本模块标记', out)
        self.hosts.write_text('')
        self.assertIn('没有本模块标记', self.run_verify())
        self.hosts.write_text('# ksu_adblock\n' + ''.join('0.0.0.0 domain%d.test\n' % i for i in range(12)))
        out = self.run_verify()
        self.assertIn('不证明实际拦截', out)
        self.assertIn('不保证实际解析或安装', out)

    def test_batched_exact_rules_and_awk_failure_fallback(self):
        self.hosts.write_text('# ksu_adblock\n0.0.0.0 doubleclick.net\n'
                              '0.0.0.0 foo.test extra\n0.0.0.0 api.installer.xiaomi.com\n'
                              '0.0.0.0 exact.test\n')
        (self.data / 'force_block.txt').write_text('exact.test\nfoo.test\nexact.test\nINVALID.test\n')
        out = self.run_verify()
        self.assertEqual(out.count('规则存在：exact.test'), 2)
        self.assertIn('未找到精确规则：foo.test', out)
        self.assertNotIn('INVALID.test', out)
        self.assertIn('当前文件含安装校验域名规则：api.installer.xiaomi.com', out)
        awk = self.bin / 'awk'
        awk.write_text('#!/bin/sh\nexit 1\n')
        awk.chmod(0o755)
        fallback = self.run_verify()
        # 两次执行可能跨秒，只比较抽样部分和汇总（不比较页首时间）。
        self.assertEqual(out[out.index('【2】'):], fallback[fallback.index('【2】'):])

    def test_probe_preserves_existing_and_cleanup(self):
        original = self.data / '.verify_chattr'
        original.write_text('user data')
        self.run_verify('ok')
        self.assertEqual(list(self.data.glob('.verify_chattr.*')), [])
        for mode, message in [('fail', '探针状态不确定'),
                              ('unmarkfail', '解除不可变标志失败'),
                              ('cleanfail', '探针清理失败')]:
            out = self.run_verify(mode)
            self.assertIn(message, out)
            self.assertIn('人工核查', out)
        dirs = list(self.data.glob('.verify_chattr.*'))
        self.assertEqual(len(dirs), 3)
        self.assertTrue(all((d / 'probe').exists() for d in dirs))
        self.assertEqual(original.read_text(), 'user data')

    def test_compare_hosts_checks_content_not_just_rule_count(self):
        self.hosts.write_text('# ksu_adblock\n0.0.0.0 a.test\n')
        full = self.data / 'hosts.full'
        full.write_text('# ksu_adblock\n0.0.0.0 b.test\n')
        self.assertIn('系统 hosts 与完整规则副本内容不一致', self.run_verify())
        full.write_text(self.hosts.read_text())
        out = self.run_verify()
        self.assertIn('系统 hosts 与完整副本内容一致', out)
        self.assertNotIn('完整规则副本内容不一致', out)
        full.write_text('different\n')
        (self.data / 'paused').touch()
        self.assertIn('当前有关闭或暂停标记', self.run_verify())

    def test_system_status_failure_and_partial_unknown_are_not_success(self):
        system = self.mod / 'scripts/system.sh'
        system.write_text('#!/bin/sh\nprintf "miui=0\\nxsof_present=0\\n"\nexit 1\n')
        out = self.run_verify()
        self.assertIn('系统广告状态未知', out)
        self.assertIn('XSOF 组件状态未知', out)
        self.assertNotIn('本机不适用', out)
        system.write_text('#!/bin/sh\nprintf "miui=1\\nsysad_off=2\\nsysad_total=4\\nanalytics=unknown\\nxsof_present=3\\nxsof_disabled=2\\nxsof_unknown=1\\n"\n')
        out = self.run_verify()
        self.assertIn('部分完成：2/4', out)
        self.assertIn('小米统计组件状态未知', out)
        self.assertIn('XSOF 组件有 1 项状态未知', out)
        self.assertNotIn('XSOF 涉诈检测组件已停用（3/3）', out)

    def test_unknown_and_read_only_status(self):
        out = self.run_verify()
        self.assertIn('冲突检查失败或结果未知', out)
        self.assertIn('锁定状态未知', out)
        self.assertIn('统计状态查询失败或结果未知', out)
        scripts = self.mod / 'scripts'
        (scripts / 'adblock.sh').write_text('echo conflict=0\n')
        (scripts / 'stats.sh').write_text('echo ipt=1\n')
        (scripts / 'splash.sh').write_text('echo locked=0\n')
        (scripts / 'pathlock.sh').write_text('echo locked=0\n')
        out = self.run_verify()
        self.assertIn('未识别到已知 hosts 冲突', out)
        self.assertIn('未验证统计规则或命中计数', out)
        self.assertNotIn('能记录命中次数', out)
        (scripts / 'splash.sh').write_text('echo locked=0\nexit 1\n')
        (scripts / 'stats.sh').write_text('echo ipt=1\nexit 1\n')
        (scripts / 'adblock.sh').write_text('echo conflict=0\nexit 1\n')
        out = self.run_verify()
        self.assertIn('冲突检查失败或结果未知', out)
        self.assertIn('锁定状态未知', out)
        self.assertIn('统计状态查询失败或结果未知', out)


if __name__ == '__main__':
    unittest.main()
