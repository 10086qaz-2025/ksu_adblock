import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from datetime import date

ROOT = Path(__file__).resolve().parents[1]


class HomeAggregateTest(unittest.TestCase):
    def test_recent_rows_and_live_refresh(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            scripts = root / 'module' / 'scripts'
            scripts.mkdir(parents=True)
            text = (ROOT / 'scripts' / 'adblock.sh').read_text()
            text = text.replace('/data/adb/', str(root / 'shadow') + '/')
            (scripts / 'adblock.sh').write_text(text)
            data = root / 'data'
            stats = data / 'stats'
            stats.mkdir(parents=True)
            hosts = root / 'hosts'
            hosts.write_text('0.0.0.0 x\n')
            env = dict(os.environ, ADB_DATA=str(data), ADB_HOSTS=str(hosts))

            def home():
                result = subprocess.run(['sh', str(scripts / 'adblock.sh'), 'home'],
                                        env=env, text=True, capture_output=True, check=True)
                return dict(line.split('=', 1) for line in result.stdout.splitlines() if '=' in line)

            self.assertEqual(home()['st_days_rows'], '0')
            today = date.today().isoformat()
            lines = [f'old-{i} {i}' for i in range(35)] + [f'{today} 21', '', f'{today} 42']
            (stats / 'days.log').write_text('\n'.join(lines) + '\n')
            result = home()
            self.assertEqual(result['st_today'], '42')
            self.assertEqual(result['st_days_rows'], '37')
            self.assertEqual(result['st_days'], ''.join(line.replace(' ', ':') + ';' for line in lines[-30:]))
            (stats / 'days.log').write_text(f'{today} 99\n')
            self.assertEqual(home()['st_today'], '99')
            (stats / 'days.log').unlink()
            (stats / 'days.log').mkdir()
            self.assertEqual(home()['st_today'], 'unknown')
            (data / 'hosts.full').mkdir()
            self.assertEqual(home()['rules'], 'unknown')


if __name__ == '__main__':
    unittest.main()
