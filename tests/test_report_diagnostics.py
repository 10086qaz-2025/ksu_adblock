"""报告新增的诊断：只输出可发现/未发现，不泄露命令行、路径或包名。"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ReportDiagnosticsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        scripts = self.root / 'module' / 'scripts'
        scripts.mkdir(parents=True)
        shutil.copy(ROOT / 'scripts' / 'report.sh', scripts / 'report.sh')
        (self.root / 'module' / 'module.prop').write_text(
            'id=ksu_adblock\nversion=v0\nversionCode=1\ndescription=x\n')
        self.data = self.root / 'data'
        self.data.mkdir()
        self.script = scripts / 'report.sh'
        self.secret = 'https://alice:password@example.org/rules?token=secret#frag'
        self.children = []

    def tearDown(self):
        for child in self.children:
            child.terminate()
            child.wait(timeout=5)

    def report(self, name='r.txt'):
        out = self.root / name
        subprocess.run(['sh', str(self.script), str(out)],
                       env=dict(os.environ, ADB_DATA=str(self.data)),
                       capture_output=True, text=True, timeout=20, check=True)
        return out.read_text()

    def test_process_scan_never_copies_command_line(self):
        fake = self.root / 'module' / 'scripts' / 'fgwatch.sh'
        fake.write_text('#!/bin/sh\nsleep 30\n')
        child = subprocess.Popen(['sh', str(fake), self.secret])
        self.children.append(child)
        time.sleep(.25)
        text = self.report()
        self.assertIn('进程记录缺失时的只读可见性 watcher = 进程可发现', text)
        self.assertIn('guard = 未知（进程记录缺失或无效）', text)
        for sensitive in (self.secret, 'alice', 'password', 'token=', 'example.org', str(child.pid)):
            self.assertNotIn(sensitive, text)

    def test_rule_generation_failure_category_and_locks(self):
        (self.root / 'module/scripts/adblock.sh').write_text('#!/bin/sh\nBUILDREV=136\n')
        (self.data / 'build.rev').write_text('131\n')
        (self.data / 'build.lock').mkdir()
        (self.data / '.whitelist.pending').mkdir()
        (self.data / 'rebuild.log').write_text('build-lock-timeout: 重建锁被占用或异常退出后遗留\n')
        text = self.report('a.txt')
        self.assertIn('规则版本 = 不一致（当前 131，期望 136）', text)
        self.assertIn('重建锁 = 存在', text)
        self.assertIn('白名单事务 = 存在', text)
        self.assertIn('后台重建失败类别 = 重建锁被占用或遗留', text)
        (self.data / 'rebuild.log').write_text('白名单事务未完成，拒绝生成规则\n')
        self.assertIn('后台重建失败类别 = 白名单事务未完成', self.report('b.txt'))
        (self.data / 'rebuild.log').write_text('build-lock-timeout ' + self.secret + '\n')
        text = self.report('c.txt')
        self.assertIn('后台重建失败类别 = 重建锁被占用或遗留', text)
        self.assertNotIn(self.secret, text)
        # 旧日志里先有挂载失败、本次是目标状态失败时，应输出最近的具体失败类别。
        (self.data / 'rebuild.log').write_text(
            'autoheal: failed (mount)\n'
            '规则目标状态未知，未生成，请人工核查\n'
            'rebuild: failed, pending retained\n')
        text = self.report('d.txt')
        self.assertIn('后台重建失败类别 = 规则目标状态未知', text)
        self.assertNotIn('挂载失败或归属未知', text)
        full = self.data / 'hosts.full'
        full.write_text('# ksu_adblock\n0.0.0.0 ads.example.test\n')
        full.chmod(0o664)
        text = self.report('e.txt')
        self.assertIn('hosts.full 权限|硬链接 = 664|1', text)

    def test_suspend_deadline_states_are_reported(self):
        text = self.report('a.txt')
        self.assertIn('暂停是否到期 = 无（到期不代表已恢复）', text)
        (self.data / 'suspended').touch()
        text = self.report('b.txt')
        self.assertIn('暂停是否到期 = 未知', text)
        (self.data / 'suspend.until').write_text('1\n')
        text = self.report('c.txt')
        self.assertIn('暂停是否到期 = 已到期', text)
        (self.data / 'suspend.until').write_text('9999999999\n')
        text = self.report('d.txt')
        self.assertIn('暂停是否到期 = 未到期', text)

    def test_disabled_marker_is_reported(self):
        text = self.report('a.txt')
        self.assertIn('拦截关闭标记 = 未发现', text)
        (self.data / 'disabled').touch()
        self.assertIn('拦截关闭标记 = 存在', self.report('b.txt'))

    def test_scan_does_not_leak_host_processes(self):
        # 不创建进程时不能把测试宿主或其他脚本当成自己的 worker
        text = self.report()
        for needle in ('guards', 'watcher', 'stats'):
            self.assertIn(f'进程记录缺失时的只读可见性 {needle} = 未发现', text)


if __name__ == '__main__':
    unittest.main()
