"""Exercise download promotion without accessing device paths or the network."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "adblock.sh"
NEW = "".join(f"new{i}.example.com\n" for i in range(20))


class DownloadPromotionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.data = self.root / "data" / "adb" / "ksu_adblock"
        self.lists = self.data / "lists"
        self.lists.mkdir(parents=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        # Rewrite absolute device paths in a private script copy, including paths
        # in recursive invocations. No real /data, /sdcard or /system is used.
        text = SCRIPT.read_text()
        for path in ("/system_ext", "/system", "/sdcard", "/data"):
            text = text.replace(path, str(self.root) + path)
        self.script = self.root / "module" / "scripts" / "adblock.sh"
        self.script.parent.mkdir(parents=True)
        self.script.write_text(text)
        (self.data / "sources.conf").write_text("test|1|Test source|https://example.invalid/list\n")
        (self.data / "disabled").touch()
        (self.data / "last_update").write_text("old last update\n")
        (self.lists / ".test.date").write_text("old date\n")
        self.stub("curl", '''#!/bin/sh
while [ "$#" -gt 0 ]; do
  if [ "$1" = -o ]; then shift; out=$1; fi
  shift
done
printf '%s' "$TEST_DOWNLOAD" > "$out"
''')
        self.stub("wget", "#!/bin/sh\nexit 99\n")
        self.stub("mv", '''#!/bin/sh
case "$*" in
  *"$TEST_LISTS/test.tmp $TEST_LISTS/test.txt"*)
    echo attempted >> "$TEST_MV_LOG"
    if [ "$TEST_MV_FAIL" = 1 ]; then echo 'injected promotion failure' >&2; exit 73; fi ;;
esac
exec /usr/bin/mv "$@"
''')
        self.env = os.environ.copy()
        self.env.update(PATH=str(self.bin) + os.pathsep + os.environ["PATH"],
                        ADB_DATA=str(self.data), ADB_HOSTS=str(self.root / "hosts"),
                        ADB_NO_MOUNT="1", TEST_DOWNLOAD=NEW,
                        TEST_LISTS=str(self.lists), TEST_MV_LOG=str(self.root / "mv.log"))

    def stub(self, name, content):
        path = self.bin / name
        path.write_text(content)
        path.chmod(0o755)

    def run_command(self, command, fail):
        result = subprocess.run(["sh", str(self.script), *command], env={**self.env, "TEST_MV_FAIL": str(int(fail))},
                                text=True, capture_output=True, timeout=30)
        self.assertTrue((self.root / "mv.log").exists(), result.stdout + result.stderr)
        return result

    def test_fetch_failed_promotion_preserves_empty_old_file_and_dates(self):
        old = self.lists / "test.txt"
        old.write_text("")  # fetch deliberately skips nonempty existing files
        result = self.run_command(["fetch", "test"], True)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(old.read_text(), "")
        self.assertEqual((self.lists / ".test.date").read_text(), "old date\n")
        self.assertEqual((self.data / "last_update").read_text(), "old last update\n")
        self.assertIn("失败", result.stdout)
        self.assertNotIn("成功", result.stdout)
        self.assertNotIn("DONE", result.stdout)
        self.assertFalse((self.lists / "test.tmp").exists())

    def test_update_failed_promotion_preserves_old_file_and_dates(self):
        old = self.lists / "test.txt"
        old.write_text("old.example.com\n")
        result = self.run_command(["update"], True)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(old.read_text(), "old.example.com\n")
        self.assertEqual((self.lists / ".test.date").read_text(), "old date\n")
        self.assertEqual((self.data / "last_update").read_text(), "old last update\n")
        self.assertIn("0 个成功，1 个失败", result.stdout)
        self.assertIn("下载失败且无有效缓存", result.stdout)
        self.assertNotIn("DONE", result.stdout)
        self.assertFalse((self.lists / "test.tmp").exists())

    def test_successful_promotions(self):
        for command in (["fetch", "test"], ["update"]):
            with self.subTest(command=command):
                (self.lists / "test.txt").write_text("")
                (self.lists / ".test.date").write_text("old date\n")
                (self.data / "last_update").write_text("old last update\n")
                result = self.run_command(command, False)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual((self.lists / "test.txt").read_text(), NEW)
                self.assertNotEqual((self.lists / ".test.date").read_text(), "old date\n")
                self.assertIn("成功", result.stdout)
                self.assertIn("DONE", result.stdout)
                if command[0] == "update":
                    self.assertNotEqual((self.data / "last_update").read_text(), "old last update\n")
                else:
                    self.assertEqual((self.data / "last_update").read_text(), "old last update\n")


if __name__ == "__main__":
    unittest.main()
