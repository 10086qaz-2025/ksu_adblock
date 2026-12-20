import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts' / 'system.sh'
COMP = 'com.xiaomi.security.xsof.XSOFProvider'


class SystemStatusRegressions(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.data = self.root / 'data'
        self.data.mkdir()
        self.db = self.root / 'fraud.db'
        self.dump = self.root / 'dump'
        self.fake('dumpsys', 'cat "$FAKE_DUMP"')
        self.fake('pm', 'exit "${PM_RC:-0}"')
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.environ['PATH'],
                        ADB_DATA=str(self.data), ADB_XSOF_DB=str(self.db),
                        FAKE_DUMP=str(self.dump))

    def fake(self, name, body):
        path = self.bin / name
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def run_system(self, *args):
        return subprocess.run(['sh', str(SCRIPT), *args], env=self.env,
                              text=True, capture_output=True)

    def test_user_zero_cannot_be_overwritten(self):
        for zero, other in [('disabled', 'enabled'), ('enabled', 'disabled')]:
            with self.subTest(zero=zero):
                self.dump.write_text(f'Packages:\n  Package [com.miui.securitycenter] (abc):\n    User 0: installed=true enabled=0\n      {zero}Components:\n        {COMP}\n    User 10: installed=true enabled=0\n      {other}Components:\n        {COMP}\nQueries:\n  User 0: other\n  User 0: other\n')
                result = self.run_system('xsof-one', 'pkg/' + COMP)
                self.assertEqual(result.stdout.strip(), zero)

    def test_unknown_without_user_zero(self):
        self.dump.write_text(f'Package [{COMP}]\n User 10: installed=true\n disabledComponents:\n  {COMP}\n')
        self.assertEqual(self.run_system('xsof-one', 'pkg/' + COMP).stdout.strip(), 'unknown')

    def test_realistic_scope_and_incomplete_or_conflicting_output(self):
        header = 'Packages:\n  Package [com.miui.securitycenter] (abc):\n    User 0: installed=true enabled=0\n'
        entry = f'      disabledComponents:\n        {COMP} (lastDisabledCaller=shell)\n'
        end = f'Queries:\n  User 0: x\n    enabledComponents:\n      {COMP}\n  User 0: y\n'
        cases = [
            (header + entry + end, 'disabled'),
            (header + entry, 'unknown'),
            (header + entry + header.split('Packages:\n', 1)[1] + entry + end, 'unknown'),
            (header + entry + f'      enabledComponents:\n        {COMP}\n' + end, 'unknown'),
            (header + entry.replace('shell)', 'com.android.system_1)') + end, 'disabled'),
            (header + entry.replace('shell)', 'bad-value)') + end, 'unknown'),
            (header.replace(' enabled=0', '') + entry + end, 'unknown'),
            (header.replace('installed=true', 'installed=false') + entry + end, 'unknown'),
            (header.replace('enabled=0', 'enabled=2') + entry + end, 'unknown'),
            (header + f'    User 10: installed=true enabled=0\n      disabledComponents:\n        {COMP}\n' + end, 'unknown'),
        ]
        for dump, expected in cases:
            with self.subTest(expected=expected, dump=dump):
                self.dump.write_text(dump)
                self.assertEqual(self.run_system('xsof-one', 'pkg/' + COMP).stdout.strip(), expected)

    def test_large_dump_is_not_passed_as_external_command_argument(self):
        self.dump.write_text('Resolver:\n' + ('x' * 220000) + '\nPackages:\n'
                             '  Package [com.miui.securitycenter] (abc):\n'
                             '    User 0: installed=true enabled=0\n'
                             f'      disabledComponents:\n        {COMP} (lastDisabledCaller=shell)\n'
                             'Queries:\n  User 0: unrelated\n  User 0: unrelated\n')
        self.assertEqual(self.run_system('xsof-one', 'pkg/' + COMP).stdout.strip(), 'disabled')
        self.assertNotIn('printf \'%s\\n\' "$_DP"', SCRIPT.read_text())

    def test_failed_package_dump_does_not_clear_database(self):
        self.db.write_text('keep')
        for body in ['exit 1', 'cat "$FAKE_DUMP"; exit 1']:
            with self.subTest(body=body):
                self.dump.write_text('User 0: partial\n')
                self.fake('dumpsys', body)
                result = self.run_system('xsof-off')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('无法安全确认', result.stdout)
                self.assertEqual(self.db.read_text(), 'keep')

    def test_purge_checks_exit_and_all_residuals(self):
        for body in ['exit 1', 'exit 0', 'rm.real -f "$2"; exit 0']:
            with self.subTest(body=body):
                self.db.write_text('data')
                Path(str(self.db) + '-wal').write_text('wal')
                self.fake('rm', body)
                self.fake('rm.real', 'exec /bin/rm "$@"')
                result = self.run_system('xsof-purge')
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn('已清空行为库', result.stdout)

    def test_absent_package_does_not_purge(self):
        self.db.write_text('keep')
        self.dump.write_text('')
        self.env['PM_RC'] = '1'
        result = self.run_system('xsof-off')
        self.assertEqual(result.returncode, 0)
        self.assertIn('skip_purge=1', result.stdout)
        self.assertEqual(self.db.read_text(), 'keep')

    def test_successful_purge(self):
        self.db.write_text('data')
        Path(str(self.db) + '-wal').write_text('wal')
        result = self.run_system('xsof-purge')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.db.exists())
        self.assertFalse(Path(str(self.db) + '-wal').exists())

    def test_missing_main_database_with_residual_wal_is_not_success(self):
        wal = Path(str(self.db) + '-wal')
        wal.write_text('keep')
        result = self.run_system('xsof-purge')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('残留', result.stdout)
        self.assertEqual(wal.read_text(), 'keep')


if __name__ == '__main__':
    unittest.main()
