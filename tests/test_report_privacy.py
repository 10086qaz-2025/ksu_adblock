import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPORT = Path(__file__).resolve().parents[1] / "scripts" / "report.sh"


class ReportPrivacyTest(unittest.TestCase):
    def run_report(self, chattr_body, ack_body="printf 'rebuild_ack_jobs=2\\nrebuild_ack_entered=1\\nrebuild_ack_unconfirmed=1\\n'", expected_ack='2|1|1', shell='sh'):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            scripts = root / "module" / "scripts"
            scripts.mkdir(parents=True)
            shutil.copyfile(REPORT, scripts / "report.sh")
            (scripts / 'rebuild_ack.sh').write_text('#!/bin/sh\n' + ack_body + '\n')
            data = root / "data"
            data.mkdir()
            (data / ".probe").write_text("user-owned")
            (data / "lists").mkdir()
            secret = "https://alice:password@example.org/rules?token=secret#fragment"
            (scripts / "adblock.sh").write_text(
                "#!/bin/sh\nprintf '%s\\n' "
                "'custom_1|1|secret-name|42|" + secret + "'\n"
            )
            (data / "update.log").write_text("✗ " + secret + "\n")
            (data / "update-ui-1.log").write_text("mount-failed " + secret + "\nUPDATE_EXIT=1\n")
            (data / "rebuild.log").write_text("autoheal: failed (mount) " + secret + "\n")
            (data / "guard.log").write_text(secret + "\n")
            (data / "custom_sources.txt").write_text("secret-name|" + secret + "\n")
            (data / "sources.conf").write_text("custom_1|1|secret-name|" + secret + "\n")
            (data / "lists" / "custom_1.txt").write_text("private-rule.example\n" + secret + "\n")
            (data / "system_applied.txt").write_text("private.package:setting\n" + secret + "\nxsof:private.package/old\nxsof:default:private.package/new\n")
            (data / "pathlock.enable").write_text('')
            (data / "pathlock.pending").write_text('/private/path/' + secret)
            (data / "pathlock_done.txt").write_text('/private/path/' + secret + '\n')
            (data / "skip_independent").write_text('')
            boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
            (data / ('.rebuild-auto-attempt.' + boot)).mkdir()
            (data / 'boot-safety.v1').write_text(boot + ' 2\n')
            (data / 'boot-safety.v1').chmod(0o600)
            (data / "guard.pid").write_text(secret + "\n")
            (data / "guard.log").write_text(
                "12-01 01:02:03 后台启动提交失败：" + secret + "\n"
                "12-02 02:03:04 规则自愈失败：" + secret + "\n"
                "12-03 03:04:05 规则自愈状态未知：" + secret + "\n")
            fakebin = root / "bin"
            fakebin.mkdir()
            (fakebin / "pm").write_text("#!/bin/sh\necho package:io.ksuadblock.skip\n")
            (fakebin / "settings").write_text("#!/bin/sh\necho 'private.package/.Service:io.ksuadblock.skip/.SkipService'\n")
            (fakebin / "pm").chmod(0o755)
            (fakebin / "settings").chmod(0o755)
            chattr = fakebin / "chattr"
            chattr.write_text("#!/bin/sh\n" + chattr_body + "\n")
            chattr.chmod(0o755)
            out = root / "report.txt"
            env = dict(os.environ, ADB_DATA=str(data), PATH=str(fakebin) + ":" + os.environ["PATH"])
            subprocess.run([shell, str(scripts / "report.sh"), str(out)], env=env, check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
            report = out.read_text()
            self.assertIn("来源1|1|2", report)
            self.assertIn("系统修改登记条数 = 4", report)
            self.assertIn("XSOF 登记格式统计 = 旧或不明=1 新格式=1", report)
            self.assertIn("待核查标记 = 存在", report)
            self.assertIn("已登记路径数 = 1", report)
            self.assertIn("组件包 = 已列出", report)
            self.assertIn("无障碍服务设置 = 已列出", report)
            self.assertIn("后台启动提交失败次数|末次时间 = 1|12-01 01:02:03", report)
            self.assertIn("规则自愈提交失败次数|末次时间 = 1|12-02 02:03:04", report)
            self.assertIn("规则自愈状态未知次数|末次时间 = 1|12-03 03:04:05", report)
            self.assertIn("退出码=1 完成标记=无 挂载失败标记=有", report)
            self.assertIn("后台重建挂载失败标记行数 = 1", report)
            self.assertIn('规则版本 = ', report)
            self.assertIn('重建锁 = ', report)
            self.assertIn('白名单事务 = ', report)
            self.assertIn('后台重建失败类别 = 挂载失败或归属未知', report)
            self.assertIn('最近页面更新失败类别 = 挂载失败或归属未知', report)
            self.assertIn('本次启动重建入口 已准备|已观察|未确认 = ' + expected_ack, report)
            self.assertIn('本次启动自动重建预约 = 存在', report)
            self.assertIn('开机安全记录 = 本次启动有效|计数=2', report)
            self.assertNotIn(boot, report)
            self.assertIn("应有规则 = 未知", report)
            self.assertIn("本进程可见规则 = ", report)
            self.assertIn("hosts.full 与系统 hosts 内容比较 = 未知", report)
            self.assertRegex(report, r"本进程精确挂载点数（system/etc\|hosts） = (未知|\d+\|\d+)")
            self.assertIn("guard = 未知（进程记录缺失或无效）", report)
            for sensitive in (secret, "alice", "password", "token=", "secret-name", "fragment", "example.org", "custom_1", "private-rule.example", "private.package"):
                self.assertNotIn(sensitive, report)
            self.assertEqual((data / ".probe").read_text(), "user-owned")
            self.assertEqual(list(data.glob(".report-probe.*")), [])
            return report

    def test_probe_success(self):
        report = self.run_report('[ -f "$2" ] || exit 1; exit 0')
        self.assertIn("chattr   = 未探测", report)

    def test_probe_failure(self):
        report = self.run_report("exit 1")
        self.assertIn("chattr   = 未探测", report)

    def test_invalid_ack_output_is_not_copied_to_report(self):
        self.run_report('exit 1', "printf 'rebuild_ack_jobs=1\\nprivate.package\\n'", '未知')

    @unittest.skipUnless(shutil.which('mksh'), 'Android-style mksh not installed')
    def test_mksh_report_counts_both_xsof_record_formats(self):
        self.run_report('exit 1', shell='mksh')


if __name__ == "__main__":
    unittest.main()
