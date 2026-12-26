import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from datetime import date
from concurrent.futures import ThreadPoolExecutor


ROOT = Path(__file__).resolve().parents[1]


class StatsReadFailures(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        scripts = self.root / 'module' / 'scripts'
        scripts.mkdir(parents=True)
        source = (ROOT / 'scripts/stats.sh').read_text()
        source = source.replace('/data/adb/', str(self.root / 'shadow') + '/')
        (scripts / 'stats.sh').write_text(source)
        shutil.copy(ROOT / 'scripts/powerlib.sh', scripts / 'powerlib.sh')
        self.script = scripts / 'stats.sh'
        self.data = self.root / 'state'
        self.stats = self.data / 'stats'
        self.stats.mkdir(parents=True)
        for name, contents in {'last': '9\n', 'boot': 'boot-a\n', 'total': '50\n',
                               'days.log': '2026-01-01 50\n', 'skips': '4\n',
                               'skipdays.log': '2026-01-01 4\n'}.items():
            (self.stats / name).write_text(contents)
        self.boot = self.root / 'boot-id'
        self.boot.write_text('boot-a\n')
        fake = self.root / 'bin'
        fake.mkdir()
        ipt = fake / 'iptables'
        ipt.write_text('''#!/bin/sh
wait=0; if [ "$1" = -w ]; then wait=1; shift; fi
printf '%s\\n' "$1" >> "$TRACE"
case "$1" in
  -S) [ "$MODE" != preflight ]; exit $? ;;
  -C) [ "$MODE" != rulefail ]; exit $? ;;
  -I) exit 1 ;;
  -n)
    [ "$MODE" = failure ] && exit 1
    if [ "$MODE" = partial ]; then echo 'Chain OUTPUT'; exit 1; fi
    [ "$MODE" = malformed ] && { echo 'unexpected output'; exit 0; }
    if [ "$MODE" = fallback ] && [ "$wait" = 1 ]; then
      echo 'Chain OUTPUT'; echo '99 1 all -- * lo 0.0.0.0/0 127.0.0.1 tcp dpt:80'; exit 1
    fi
    echo 'Chain OUTPUT (policy ACCEPT)'
    echo ' pkts bytes target prot opt in out source destination'
    case "$MODE" in
      missing) echo '0 0 all -- * lo 0.0.0.0/0 127.0.0.1 tcp dpt:80'; exit 0 ;;
      invalid) count=bad ;;
      positive|fallback) count=12 ;;
      *) count=0 ;;
    esac
    echo "$count 6000 all -- * lo 0.0.0.0/0 127.0.0.1 tcp dpt:80"
    echo '0 0 all -- * lo 0.0.0.0/0 127.0.0.1 tcp dpt:443'
    exit 0
    ;;
  *) exit 1 ;;
esac
''')
        ipt.chmod(0o755)
        self.env = dict(os.environ, ADB_DATA=str(self.data), BOOT_ID_FILE=str(self.boot), TRACE=str(self.root / 'calls'),
                        PATH=str(fake) + ':' + os.environ['PATH'])

    def run_stats(self, action, mode):
        return subprocess.run(['sh', str(self.script), action], env=dict(self.env, MODE=mode),
                              text=True, capture_output=True, timeout=15)

    def snapshot(self):
        return {p.name: p.read_bytes() for p in self.stats.iterdir()}

    def test_harvest_does_not_change_state_after_read_failure(self):
        before = self.snapshot()
        for mode in ('failure', 'partial', 'malformed', 'missing', 'invalid', 'rulefail', 'preflight'):
            with self.subTest(mode=mode):
                result = self.run_stats('harvest', mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.snapshot(), before)

    def test_no_insert_on_preflight_failure_or_replay_after_failure(self):
        calls = self.root / 'calls'
        self.run_stats('harvest', 'preflight')
        self.assertNotIn('-I', calls.read_text().splitlines())
        calls.unlink()
        self.run_stats('harvest', 'rulefail')
        self.assertEqual(calls.read_text().splitlines().count('-I'), 1)

    def test_reset_rejects_failed_read_and_missing_boot(self):
        before = self.snapshot()
        for mode in ('failure', 'partial', 'malformed', 'missing', 'invalid'):
            with self.subTest(mode=mode):
                result = self.run_stats('reset', mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn('ok', result.stdout)
                self.assertEqual(self.snapshot(), before)
        self.boot.unlink()
        result = self.run_stats('reset', 'ok')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.snapshot(), before)

    def test_reset_accepts_confirmed_zero(self):
        result = self.run_stats('reset', 'ok')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'ok')
        self.assertEqual((self.stats / 'last').read_text(), '0\n')
        self.assertEqual((self.stats / 'boot').read_text(), 'boot-a\n')
        self.assertFalse((self.stats / 'total').exists())

    def test_valid_harvest_and_skip_increment(self):
        result = self.run_stats('harvest', 'positive')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.stats / 'last').read_text(), '12\n')
        self.assertEqual((self.stats / 'total').read_text(), '53\n')
        result = self.run_stats('skipadd', 'ok')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.stats / 'skips').read_text(), '5\n')

    def test_missing_skip_history_cannot_zero_out_today(self):
        (self.stats / 'days.log').write_text(f'{date.today().isoformat()} 29\n')
        (self.stats / 'skipdays.log').unlink()
        result = self.run_stats('status', 'ok')
        self.assertIn('today=29\n', result.stdout)
        self.assertIn('skiptoday=0\n', result.stdout)

    def test_parallel_harvests_do_not_count_the_same_delta_twice(self):
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: self.run_stats('harvest', 'positive'), range(4)))
        self.assertTrue(all(r.returncode == 0 for r in results))
        self.assertEqual((self.stats / 'total').read_text(), '53\n')

    def test_harvest_retries_when_previous_writer_releases_before_stat(self):
        wrapper = self.root / 'bin/mkdir'
        flag = self.root / 'released'
        real = shutil.which('mkdir')
        wrapper.write_text(f'''#!/bin/sh
case "$1" in
  */.write-lock.boot-a) if [ ! -e '{flag}' ]; then : > '{flag}'; exit 1; fi ;;
esac
exec '{real}' "$@"
''')
        wrapper.chmod(0o755)
        r = self.run_stats('harvest', 'positive')
        self.assertTrue(flag.exists())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.stats / 'total').read_text(), '53\n')

    def test_unknown_lock_blocks_reset_and_is_preserved(self):
        lock = self.stats / '.write-lock.boot-a'
        lock.mkdir()
        unknown = lock / 'unknown'
        unknown.touch()
        self.assertNotEqual(self.run_stats('reset', 'ok').returncode, 0)
        self.assertTrue(unknown.exists())
        self.assertEqual((self.stats / 'total').read_text(), '50\n')

    def test_failed_partial_probe_is_not_added_to_retry_result(self):
        result = self.run_stats('harvest', 'fallback')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.stats / 'last').read_text(), '12\n')
        self.assertEqual((self.stats / 'total').read_text(), '53\n')

    def test_invalid_total_is_not_overwritten(self):
        (self.stats / 'total').write_text('corrupt\n')
        result = self.run_stats('harvest', 'positive')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.stats / 'total').read_text(), 'corrupt\n')
        self.assertEqual((self.stats / 'last').read_text(), '9\n')

    def test_empty_total_is_not_treated_as_zero(self):
        (self.stats / 'total').write_text('')
        result = self.run_stats('harvest', 'positive')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.stats / 'total').read_text(), '')

    def test_reset_preserves_history_when_baseline_path_is_invalid(self):
        (self.stats / 'last').unlink()
        (self.stats / 'last').mkdir()
        result = self.run_stats('reset', 'ok')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.stats / 'total').read_text(), '50\n')
        self.assertEqual((self.stats / 'skips').read_text(), '4\n')


if __name__ == '__main__':
    unittest.main()
