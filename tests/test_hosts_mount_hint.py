import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


class MountHintTest(unittest.TestCase):
    def test_only_single_deleted_module_bind_with_distinct_unlinked_inode_is_classified(self):
        source = (Path(__file__).resolve().parents[1] / 'scripts/adblock.sh').read_text()
        helper = re.search(r'^hosts_mount_hint\(\) \{\n.*?^\}', source, re.M | re.S)[0]
        root_row = '1 0 8:1 / / rw - ext4 /dev/root rw\n'
        module = '/adb/modules/ksu_adblock/system/etc/hosts'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            probe, live, hosts = [root / n for n in ('mountinfo', 'live', 'hosts')]
            live.touch(); hosts.touch()
            helper = helper.replace('/proc/self/mountinfo', str(probe))
            helper = helper.replace('"/system/etc/hosts"', f'"{live}"').replace(' /system/etc/hosts ', f' {live} ')
            helper = helper.replace('"/system/etc"', f'"{live.parent}"')
            script = '''stat() {
              if [ "$3" = "$HOSTS" ]; then echo 4:20; else echo "$LIVE_ID"; fi
            }
            ''' + helper + '\nhosts_mount_hint\n'
            def row(src, ident=2):
                return f'{ident} 1 8:1 {src} {live} ro - ext4 /dev/root ro\n'
            tests = [
                (root_row + row(module + '//deleted'), '4:21:0', 'old-module-file'),
                (root_row + row(module + '//deleted'), '4:20:0', 'occupied'),
                (root_row + row(module + '//deleted'), '4:21:1', 'occupied'),
                (root_row + row('/foreign' + module + '//deleted'), '4:21:0', 'occupied'),
                (root_row + row(module), '4:21:0', 'occupied'),
                (root_row + row(module + '//deleted') + row('/other', 3), '4:21:0', 'occupied'),
                (row(module + '//deleted'), '4:21:0', 'unknown'),
                (root_row + 'bad row\n', '4:21:0', 'unknown'),
                (root_row, '4:21:0', 'none'),
                (root_row + f'2 1 0:2 / {live.parent} rw - overlay KSU rw\n', '4:21:0', 'none'),
                (root_row + f'2 1 0:2 / {live.parent} rw - overlay foreign rw\n', '4:21:0', 'occupied'),
                (root_row + f'2 1 0:2 / {live.parent} rw - tmpfs KSU rw\n', '4:21:0', 'occupied'),
            ]
            for table, stat_result, kind in tests:
                with self.subTest(kind=kind, stat=stat_result, table=table):
                    probe.write_text(table)
                    env = dict(os.environ, AWK='awk', HOSTS=str(hosts), LIVE_ID=stat_result)
                    result = subprocess.run(['sh', '-c', script], env=env, text=True,
                                            capture_output=True, check=True, timeout=5)
                    self.assertEqual(result.stdout.strip(), 'hosts_mount_hint=' + kind, result.stderr)


if __name__ == '__main__':
    unittest.main()
