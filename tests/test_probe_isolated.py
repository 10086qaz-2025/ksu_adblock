#!/usr/bin/env python3
"""Probe regression tests: shadow DATA, stubbed network, no Android access."""
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts' / 'adblock.sh'


class ProbeTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        module = self.root / 'module'
        (module / 'scripts').mkdir(parents=True)
        shutil.copytree(SCRIPT.parent.parent / 'rules', module / 'rules')
        self.script = module / 'scripts' / 'adblock.sh'
        source = SCRIPT.read_text().replace('/data', str(self.root / 'fake-data'))
        source = source.replace('/system', str(self.root / 'fake-system'))
        self.script.write_text(source)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.stub('curl', 'printf "200 0.12"\n')
        self.env = dict(os.environ, ADB_DATA=str(self.data),
                        ADB_HOSTS=str(self.root / 'hosts'),
                        PATH=str(self.bin) + ':/usr/bin:/bin')

    def tearDown(self):
        self.temp.cleanup()

    def stub(self, name, body):
        path = self.bin / name
        path.write_text('#!/bin/sh\n' + body)
        path.chmod(0o755)

    def run_probe(self):
        return subprocess.run(['sh', str(self.script), 'probe'], env=self.env,
                              text=True, capture_output=True, timeout=20)

    def run_remember(self, host='new.example'):
        source = self.script.read_text()
        start = source.index('remember_good() (')
        end = source.index('\n)\n', start) + 2
        command = source[start:end] + '\nDATA=$ADB_DATA\nremember_good "$1"\n'
        return subprocess.run(['sh', '-c', command, 'test', host], env=self.env,
                              text=True, capture_output=True, timeout=20)

    def test_remember_updates_literal_matches_and_preserves_legacy_temp(self):
        (self.data / 'good_hosts').write_text('newXexample\nnew.example\nold\n')
        (self.data / 'good_hosts.t').write_text('user data')
        result = self.run_remember()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.data / 'good_hosts').read_text(),
                         'new.example\nnewXexample\nold\n')
        self.assertEqual((self.data / 'good_hosts.t').read_text(), 'user data')
        self.assertFalse(list(self.data.glob('.remember-good.*')))

    def test_remember_failures_preserve_old_data(self):
        for command, body in (
            ('cat', 'case "$1" in "$ADB_DATA/good_hosts") exit 1;; esac\nexec /bin/cat "$@"\n'),
            ('grep', 'exit 2\n'),
            ('head', 'exit 1\n'),
            ('mv', 'exit 1\n'),
            ('mktemp', 'exit 1\n'),
        ):
            with self.subTest(command=command):
                (self.data / 'good_hosts').write_text('old\n')
                self.stub(command, body)
                result = self.run_remember()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((self.data / 'good_hosts').read_text(), 'old\n')
                self.assertFalse(list(self.data.glob('.remember-good.*')))
                (self.bin / command).unlink()

    def test_remember_missing_or_unreadable_old_file(self):
        result = self.run_remember()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.data / 'good_hosts').read_text(), 'new.example\n')
        (self.data / 'good_hosts').unlink()
        (self.data / 'good_hosts').symlink_to('missing-target')
        result = self.run_remember()
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.data / 'good_hosts').is_symlink())

    def test_existing_symlink_is_preserved_by_both_writers(self):
        target = self.root / 'external-data'
        target.write_text('preserve\n')
        link = self.data / 'good_hosts'
        link.symlink_to(target)
        self.assertNotEqual(self.run_remember().returncode, 0)
        self.assertNotEqual(self.run_probe().returncode, 0)
        self.assertTrue(link.is_symlink())
        self.assertEqual(target.read_text(), 'preserve\n')

    def test_success_preserves_existing_probe_directory(self):
        old = self.data / 'probe.tmp'
        old.mkdir()
        (old / 'user-data').write_text('keep')
        result = self.run_probe()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((old / 'user-data').read_text(), 'keep')
        self.assertIn('cdn.jsdelivr.net', (self.data / 'good_hosts').read_text())
        self.assertFalse(list(self.data.glob('.probe.*')))

    def test_failed_replace_preserves_old_data_and_reports_failure(self):
        (self.data / 'good_hosts').write_text('old\n')
        self.stub('mv', 'exit 1\n')
        result = self.run_probe()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.data / 'good_hosts').read_text(), 'old\n')
        self.assertNotIn('已记住', result.stdout)
        self.assertNotIn('DONE', result.stdout)

    def test_no_connectivity_preserves_old_data(self):
        (self.data / 'good_hosts').write_text('old\n')
        self.stub('curl', 'printf "000 0"\n')
        result = self.run_probe()
        self.assertEqual(result.returncode, 0)
        self.assertEqual((self.data / 'good_hosts').read_text(), 'old\n')
        self.assertIn('没有任何线路连通', result.stdout)

    def test_curl_failure_with_partial_success_text_is_not_success(self):
        (self.data / 'good_hosts').write_text('old\n')
        self.stub('curl', 'printf "200 0.12"\nexit 1\n')
        result = self.run_probe()
        self.assertEqual(result.returncode, 0)
        self.assertEqual((self.data / 'good_hosts').read_text(), 'old\n')
        self.assertNotIn('已记住', result.stdout)

    def test_sort_failure_preserves_old_data(self):
        (self.data / 'good_hosts').write_text('old\n')
        self.stub('sort', 'exit 1\n')
        result = self.run_probe()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.data / 'good_hosts').read_text(), 'old\n')
        self.assertNotIn('DONE', result.stdout)

    def test_interrupted_probe_preserves_old_data(self):
        (self.data / 'good_hosts').write_text('old\n')
        self.stub('curl', 'sleep 2\nprintf "200 0.12"\n')
        process = subprocess.Popen(['sh', str(self.script), 'probe'], env=self.env,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, start_new_session=True)
        try:
            deadline = time.monotonic() + 5
            while not list(self.data.glob('.probe.*')) and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(list(self.data.glob('.probe.*')))
            os.killpg(process.pid, signal.SIGTERM)
            out, err = process.communicate(timeout=10)
            self.assertNotEqual(process.returncode, 0, (out, err))
            self.assertEqual((self.data / 'good_hosts').read_text(), 'old\n')
            self.assertNotIn('已记住', out)
        finally:
            if process.poll() is None:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            process.communicate(timeout=10)

    def test_terminating_only_main_process_does_not_commit_later(self):
        (self.data / 'good_hosts').write_text('old\n')
        self.stub('curl', 'sleep 2\nprintf "200 0.12"\n')
        process = subprocess.Popen(['sh', str(self.script), 'probe'], env=self.env,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, start_new_session=True)
        try:
            deadline = time.monotonic() + 5
            while not list(self.data.glob('.probe.*')) and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(list(self.data.glob('.probe.*')))
            process.terminate()
            out, err = process.communicate(timeout=10)
            self.assertNotEqual(process.returncode, 0, (out, err))
            time.sleep(2.5)  # 让模拟网络子进程结束，检查没有延迟提交。
            self.assertEqual((self.data / 'good_hosts').read_text(), 'old\n')
        finally:
            if process.poll() is None:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.communicate(timeout=10)

    def test_concurrent_probes_do_not_share_scratch(self):
        processes = [subprocess.Popen(['sh', str(self.script), 'probe'], env=self.env,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                      text=True, start_new_session=True) for _ in range(2)]
        try:
            for process in processes:
                out, err = process.communicate(timeout=20)
                self.assertEqual(process.returncode, 0, (out, err))
        finally:
            for process in processes:
                if process.poll() is None:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                process.communicate(timeout=5)
        self.assertIn('cdn.jsdelivr.net', (self.data / 'good_hosts').read_text())
        self.assertFalse(list(self.data.glob('.probe.*')))


if __name__ == '__main__':
    unittest.main()
