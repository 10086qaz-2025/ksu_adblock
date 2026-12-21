"""Private filesystem simulation; never invokes Android rebuild or mounts."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

MODULE = Path(__file__).resolve().parents[1]


@unittest.skipUnless(os.getuid() == 0, 'protocol requires root ownership')
class RebuildAckTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.data = Path(self.tmp.name) / 'data'
        self.data.mkdir(mode=0o700)
        self.env = {**os.environ, 'ADB_DATA': str(self.data)}
        self.helper = MODULE / 'scripts/rebuild_ack.sh'

    def helper_run(self, *args):
        return subprocess.run(['/bin/sh', str(self.helper), *map(str, args)],
                              env=self.env, capture_output=True, text=True, timeout=5)

    def prepare(self):
        p = self.helper_run('prepare')
        self.assertEqual(p.returncode, 0, p.stderr)
        return Path(p.stdout.strip())

    def test_entry_only_not_wrapper_or_success(self):
        job = self.prepare()
        self.assertFalse((job / 'entered').exists())
        # Execute the real case prefix with a failed build, never the real build.
        text = (MODULE / 'scripts/adblock.sh').read_text()
        part = text.split('  rebuild)\n', 1)[1].split("    build || { echo 'rebuild-failed'; exit 1; }", 1)[0]
        script = 'MODDIR=$1\nshift\nbuild() { return 1; }\ncase "$1" in\nrebuild)\n' + part + "build || exit 1 ;;\nesac\n"
        env = {**self.env, 'ADB_REBUILD_ACK_DIR': str(job)}
        p = subprocess.Popen(['/bin/sh', '-c', script, '_', str(MODULE), 'rebuild'],
                             env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        p.communicate(timeout=5)
        self.assertEqual(p.returncode, 1)
        fields = (job / 'entered').read_text().splitlines()
        self.assertEqual(fields[0], 'entered-v1')
        self.assertEqual(fields[1], Path('/proc/sys/kernel/random/boot_id').read_text().strip())
        self.assertEqual(fields[3], str(p.pid))
        self.assertTrue(fields[3].isdigit() and fields[4].isdigit())

    def test_no_overwrite_and_path_rejection(self):
        job = self.prepare()
        result = self.helper_run('entered', job, os.getpid())
        self.assertEqual(result.returncode, 0, result.stderr)
        original = (job / 'entered').read_bytes()
        self.assertNotEqual(self.helper_run('entered', job, os.getpid()).returncode, 0)
        self.assertEqual((job / 'entered').read_bytes(), original)
        self.assertNotEqual(self.helper_run('entered', str(job) + '/../other', os.getpid()).returncode, 0)
        bad = self.data / 'rebuild-ack-v1' / 'job.bad.0123456789ab'
        bad.mkdir(mode=0o700)
        self.assertNotEqual(self.helper_run('entered', bad, os.getpid()).returncode, 0)

    def test_untrusted_existing_root_is_unknown(self):
        (self.data / 'rebuild-ack-v1').mkdir(mode=0o700)
        self.assertNotEqual(self.helper_run('prepare').returncode, 0)
        self.assertFalse((self.data / 'rebuild-ack-v1' / 'format').exists())

    def test_format_must_be_private_single_link(self):
        self.prepare()
        marker = self.data / 'rebuild-ack-v1' / 'format'
        marker.chmod(0o644)
        self.assertNotEqual(self.helper_run('prepare').returncode, 0)
        marker.chmod(0o600)
        os.link(marker, self.data / 'extra-link')
        self.assertNotEqual(self.helper_run('prepare').returncode, 0)

    def test_existing_directory_at_publication_is_not_modified(self):
        job = self.prepare()
        (job / 'entered').mkdir()
        result = self.helper_run('entered', job, os.getpid())
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(list((job / 'entered').iterdir()), [])

    def test_concurrent_claim_only_one_writer(self):
        job = self.prepare()
        cmd = ['/bin/sh', str(self.helper), 'entered', str(job), str(os.getpid())]
        workers = [subprocess.Popen(cmd, env=self.env, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE) for _ in range(8)]
        for worker in workers:
            worker.communicate(timeout=5)
        self.assertEqual(sum(worker.returncode == 0 for worker in workers), 1)
        self.assertEqual((job / 'entered').read_text().splitlines()[0], 'entered-v1')

    def test_summary_is_bounded_anonymous_historical_evidence(self):
        self.assertEqual(self.helper_run('summary').stdout.strip(), 'rebuild_ack=none')
        entered, waiting = self.prepare(), self.prepare()
        self.assertEqual(self.helper_run('entered', entered, os.getpid()).returncode, 0)
        summary = self.helper_run('summary')
        self.assertEqual(summary.returncode, 0, summary.stderr)
        self.assertIn('rebuild_ack_jobs=2\n', summary.stdout)
        self.assertIn('rebuild_ack_entered=1\n', summary.stdout)
        self.assertIn('rebuild_ack_unconfirmed=1\n', summary.stdout)
        self.assertNotIn(str(entered), summary.stdout)
        self.assertNotIn(str(os.getpid()), summary.stdout)
        (entered / 'entered').write_text('damaged')
        summary = self.helper_run('summary')
        self.assertNotEqual(summary.returncode, 0)
        self.assertEqual(summary.stdout.strip(), 'rebuild_ack=unknown')
        self.assertTrue(waiting.is_dir())

    def test_cap_and_untrusted_prepare_lock_never_delete_items(self):
        first = self.prepare()
        boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        root = self.data / 'rebuild-ack-v1'
        for i in range(63):
            (root / ('job.' + boot + '.' + format(i, '012d'))).mkdir(mode=0o700)
        self.assertNotEqual(self.helper_run('prepare').returncode, 0)
        self.assertTrue(first.is_dir())
        lock = root / ('prepare.' + boot + '.lock')
        lock.mkdir()
        (lock / 'unknown').write_text('keep')
        self.assertNotEqual(self.helper_run('prepare').returncode, 0)
        self.assertEqual((lock / 'unknown').read_text(), 'keep')
        self.assertEqual(self.helper_run('summary').stdout.strip(), 'rebuild_ack=unknown')

    def test_boot_id_unavailable_is_unknown(self):
        bindir = self.data / 'bin'
        bindir.mkdir()
        fake = bindir / 'cat'
        fake.write_text('#!/bin/sh\nexit 1\n')
        fake.chmod(0o755)
        self.env['PATH'] = str(bindir) + os.pathsep + self.env['PATH']
        self.assertNotEqual(self.helper_run('prepare').returncode, 0)


if __name__ == '__main__':
    unittest.main()
