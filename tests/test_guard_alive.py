import os
from pathlib import Path
import subprocess
import tempfile
import unittest


GUARD = Path(__file__).resolve().parents[1] / "scripts" / "guard.sh"


class GuardAliveTest(unittest.TestCase):
    def test_reused_pid_zombie_and_matching_script(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proc = root / "proc" / "123"
            proc.mkdir(parents=True)
            pidfile = root / "guarded.pid"
            pidfile.write_text("123\n")
            (proc / "stat").write_text("123 (name with ) paren) S 1\n")
            (proc / "cmdline").write_bytes(b"sh\0/module/scripts/fgwatch.sh\0")

            source = GUARD.read_text()
            body = source.split("alive() {", 1)[1].split("\n}", 1)[0]
            # Replace only the proc root in the extracted production function.
            body = body.replace('/proc/$p/', '$TEST_PROC/$p/')
            script = r'''
alive() { BODY
}
check() { if alive "$PIDFILE" fgwatch.sh; then echo alive; else echo dead; fi; }
check
printf 'sh\0/other/unrelated.sh\0' > "$TEST_PROC/123/cmdline"
check
printf '123 (other) Z 1\n' > "$TEST_PROC/123/stat"
printf 'sh\0/module/scripts/fgwatch.sh\0' > "$TEST_PROC/123/cmdline"
check
printf '123 (other) S 1\n' > "$TEST_PROC/123/stat"
check
'''.replace("BODY", body)
            env = dict(os.environ, TEST_PROC=str(root / "proc"), PIDFILE=str(pidfile))
            result = subprocess.run(["/bin/sh", "-c", script], env=env,
                                    text=True, capture_output=True, check=True)
            self.assertEqual(result.stdout.splitlines(), ["alive", "dead", "dead", "alive"])


if __name__ == "__main__":
    unittest.main()
