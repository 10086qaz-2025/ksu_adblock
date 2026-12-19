import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPORT = Path(__file__).resolve().parents[1] / "scripts" / "report.sh"


class ReportPrivacyTest(unittest.TestCase):
    def run_report(self, chattr_body):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            scripts = root / "module" / "scripts"
            scripts.mkdir(parents=True)
            shutil.copyfile(REPORT, scripts / "report.sh")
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
            (data / "guard.log").write_text(secret + "\n")
            (data / "custom_sources.txt").write_text("secret-name|" + secret + "\n")
            fakebin = root / "bin"
            fakebin.mkdir()
            chattr = fakebin / "chattr"
            chattr.write_text("#!/bin/sh\n" + chattr_body + "\n")
            chattr.chmod(0o755)
            out = root / "report.txt"
            env = dict(os.environ, ADB_DATA=str(data), PATH=str(fakebin) + ":" + os.environ["PATH"])
            subprocess.run(["sh", str(scripts / "report.sh"), str(out)], env=env, check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
            report = out.read_text()
            self.assertIn("来源1|1|42", report)
            for sensitive in (secret, "alice", "password", "token=", "secret-name", "fragment", "example.org", "custom_1"):
                self.assertNotIn(sensitive, report)
            self.assertEqual((data / ".probe").read_text(), "user-owned")
            self.assertEqual(list(data.glob(".report-probe.*")), [])
            return report

    def test_probe_success(self):
        report = self.run_report('[ -f "$2" ] || exit 1; exit 0')
        self.assertIn("chattr   = 可用", report)

    def test_probe_failure(self):
        report = self.run_report("exit 1")
        self.assertIn("chattr   = 不可用", report)


if __name__ == "__main__":
    unittest.main()
