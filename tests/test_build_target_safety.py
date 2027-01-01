#!/usr/bin/env python3
"""Isolated tests for build publication; no Android paths or processes."""
import os
from pathlib import Path
import subprocess
import unittest
from test_hosts_rebuild import HostsRebuildTest


class BuildTargetSafety(unittest.TestCase):
    setUp = HostsRebuildTest.setUp

    def run_build(self):
        return subprocess.run(['sh', str(self.script), 'rebuild'], env=self.env,
                              text=True, capture_output=True, timeout=60)

    def test_untrusted_targets_are_preserved(self):
        for target in ('build.rev', 'hosts.full'):
            for kind in ('symlink', 'directory', 'hardlink'):
                with self.subTest(target=target, kind=kind):
                    path = self.data / target
                    outside = self.root / 'outside'
                    outside.write_text('original\n')
                    if kind == 'symlink': path.symlink_to(outside)
                    elif kind == 'directory': path.mkdir()
                    else: os.link(outside, path)
                    result = self.run_build()
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertEqual(outside.read_text(), 'original\n')
                    self.assertFalse(self.hosts.exists())
                    if kind == 'directory': path.rmdir()
                    else: path.unlink()
                    outside.unlink()

    def test_malformed_revision_preserved(self):
        target = self.data / 'build.rev'
        for content in ('', '12', 'abc\n', '12\n34\n', '12345678901\n'):
            with self.subTest(content=content):
                target.write_text(content)
                result = self.run_build()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(target.read_text(), content)
                self.assertFalse(self.hosts.exists())

    def test_target_changed_before_publish(self):
        target = self.data / 'build.rev'
        target.write_text('120\n')
        text = self.script.read_text()
        needle = '  if ! build_targets_check || [ "$(build_target_state "$DATA/.srcs.prev")" != "$BUILD_SRC_STATE" ] || ! mv -fT "$_full_stage"'
        self.assertIn(needle, text)
        text = text.replace(needle, '  printf "changed\\n" > "$DATA/build.rev"\n' + needle, 1)
        self.script.write_text(text)
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(target.read_text(), 'changed\n')
        self.assertFalse((self.data / 'hosts.full').exists())

    def test_revision_publication_failure_is_reported(self):
        target = self.data / 'build.rev'
        target.write_text('120\n')
        text = self.script.read_text()
        needle = '|| ! mv -fT "$_build_stage/rev" "$DATA/build.rev"'
        self.assertIn(needle, text)
        self.script.write_text(text.replace(needle, '|| ! false', 1))
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(target.read_text(), '120\n')
        self.assertIn('版本记录未发布', result.stderr)

    def test_two_cooperative_builds_serialize(self):
        args = ['sh', str(self.script), 'rebuild']
        one = subprocess.Popen(args, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        two = subprocess.Popen(args, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        for proc in (one, two):
            out, err = proc.communicate(timeout=90)
            self.assertEqual(proc.returncode, 0, out + err)
        expected = next(s.split('=', 1)[1] for s in self.script.read_text().splitlines() if s.startswith('BUILDREV='))
        self.assertEqual((self.data / 'build.rev').read_text(), expected + '\n')
        self.assertIn('ads.example.test', (self.data / 'hosts.full').read_text())

    def test_automatic_resume_requires_gate_manual_does_not(self):
        text = self.script.read_text()
        text = text.replace("    mount_clear || { echo '恢复未确认：挂载归属未知' >&2; exit 1; }", '    : # isolated mount stub')
        start = text.index('mount_now() {')
        end = text.index('\n}\n\n# 重建锁', start) + 3
        text = text[:start] + 'mount_now() { return 0; }\n' + text[end:]
        self.script.write_text(text)
        gate = self.module / 'scripts/rebuild_gate.sh'
        gate.write_text('echo called >> "$ADB_DATA/gate-calls"\nexit 1\n')
        (self.data / 'paused').touch()
        auto = subprocess.run(['sh', str(self.script), 'resume'],
                              env=self.env | {'ADB_AUTOMATIC_RESUME': '1'},
                              text=True, capture_output=True, timeout=60)
        self.assertNotEqual(auto.returncode, 0)
        self.assertIn('resume-build-unconfirmed', auto.stderr)
        self.assertFalse((self.data / 'hosts.full').exists())
        manual = subprocess.run(['sh', str(self.script), 'resume'], env=self.env,
                                text=True, capture_output=True, timeout=60)
        self.assertEqual(manual.returncode, 0, manual.stdout + manual.stderr)
        self.assertTrue((self.data / 'hosts.full').exists())
        self.assertEqual((self.data / 'gate-calls').read_text(), 'called\n')

    def test_resume_rejects_symlinked_full_rules(self):
        target = self.root / 'foreign'
        target.write_text('private contents\n')
        (self.data / 'hosts.full').symlink_to(target)
        (self.data / 'paused').touch()
        text = self.script.read_text().replace("    mount_clear || { echo '恢复未确认：挂载归属未知' >&2; exit 1; }", '    : # isolated mount stub')
        self.script.write_text(text)
        result = subprocess.run(['sh', str(self.script), 'resume'], env=self.env,
                                text=True, capture_output=True, timeout=60)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('resume-rules-unknown', result.stderr)
        self.assertTrue((self.data / 'hosts.full').is_symlink())
        self.assertEqual(target.read_text(), 'private contents\n')
        self.assertFalse(self.hosts.exists())

    def test_legacy_scratch_links_are_never_followed_or_removed(self):
        foreign = self.root / 'foreign'
        foreign.write_text('preserve me\n')
        names = ('build.hosts', 'build.dom', 'build.srcs', 'build.fin',
                 'whitelist.txt.mid', 'whitelist.txt.mid.raw')
        for name in names:
            (self.data / name).symlink_to(foreign)
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(foreign.read_text(), 'preserve me\n')
        for name in names:
            self.assertTrue((self.data / name).is_symlink())
        self.assertEqual(list(self.data.glob('.build-work.*')), [])

    def test_source_normalization_failure_cannot_publish_partial_rules(self):
        history = self.data / '.srcs.prev'
        history.write_text('old|1|name|url\n')
        text = self.script.read_text()
        start = text.index('\nnorm() {') + 1
        end = text.index('\n}\n', start) + 3
        self.script.write_text(text[:start] + 'norm() { return 1; }\n' + text[end:])
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(history.read_text(), 'old|1|name|url\n')
        self.assertFalse((self.data / 'hosts.full').exists())

    def test_cache_link_or_hardlink_is_bypassed_without_modifying_target(self):
        cache = self.data / 'cache'
        cache.mkdir()
        foreign = self.root / 'foreign'
        foreign.write_text('keep\n')
        entry = cache / 'example.txt'
        for kind in ('symlink', 'hardlink'):
            with self.subTest(kind=kind):
                if kind == 'symlink': entry.symlink_to(foreign)
                else: os.link(foreign, entry)
                result = self.run_build()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(foreign.read_text(), 'keep\n')
                entry.unlink()

    def test_builtin_path_traversal_is_rejected(self):
        (self.data / 'sources.conf').write_text('safe|1|n|builtin:../../foreign\n')
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.data / 'hosts.full').exists())

    def test_upgrade_allows_changed_domains_without_modifying_old_inode(self):
        full = self.data / 'hosts.full'
        previous = '0.0.0.0 old.example.test\n'
        full.write_text(previous)
        self.hosts.write_text('old module output\n')
        old_inode = self.root / 'old-mounted-inode'
        os.link(self.hosts, old_inode)
        def upgrade():
            return subprocess.run(['sh', str(self.script), 'rebuild'], env=dict(self.env, ADB_UPGRADE_RULES='1'),
                                  text=True, capture_output=True, timeout=60)
        accepted = upgrade()
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertNotIn('old.example.test', full.read_text())
        self.assertEqual(old_inode.read_text(), 'old module output\n')
        (self.module / 'rules/example.txt').write_text('old.example.test\nnew.example.test\n')
        accepted = upgrade()
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertEqual(self.hosts.read_text(), 'old module output\n')
        self.assertEqual(self.hosts.stat().st_ino, old_inode.stat().st_ino)
        self.assertIn('0.0.0.0 new.example.test', full.read_text())
        self.assertEqual(old_inode.read_text(), 'old module output\n')

    def test_legacy_writable_full_is_atomically_regenerated_not_chmodded(self):
        full = self.data / 'hosts.full'
        original = '# ksu_adblock\n0.0.0.0 old.example.test\n'
        full.write_text(original)
        full.chmod(0o666)
        (self.data / 'build.rev').write_text('131\n')
        with full.open() as previous:
            result = self.run_build()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotEqual(full.stat().st_ino, os.fstat(previous.fileno()).st_ino)
            self.assertEqual(os.fstat(previous.fileno()).st_mode & 0o777, 0o666)
            self.assertEqual(previous.read(), original)
        self.assertEqual(full.stat().st_mode & 0o777, 0o644)
        self.assertIn('0.0.0.0 ads.example.test', full.read_text())

    def test_legacy_umask_002_targets_are_regenerated(self):
        full = self.data / 'hosts.full'
        full.write_text('# ksu_adblock\n0.0.0.0 old.example.test\n')
        full.chmod(0o664)
        rev = self.data / 'build.rev'
        rev.write_text('131\n')
        rev.chmod(0o664)
        expected = next(s.split('=', 1)[1] for s in self.script.read_text().splitlines()
                        if s.startswith('BUILDREV='))
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(full.stat().st_mode & 0o777, 0o644)
        self.assertEqual(rev.read_text(), expected + '\n')
        self.assertIn('0.0.0.0 ads.example.test', full.read_text())

    def test_writable_unknown_copy_is_not_recognized_as_legacy(self):
        full = self.data / 'hosts.full'
        for rev, text, mode in [('131', '# unknown\n0.0.0.0 old.example.test\n', 0o666),
                                ('999', '# ksu_adblock\n0.0.0.0 old.example.test\n', 0o666),
                                ('131', '# ksu_adblock\n0.0.0.0 old.example.test\n', 0o777)]:
            with self.subTest(rev=rev, mode=mode, text=text):
                (self.data / 'build.rev').write_text(rev + '\n')
                full.write_text(text)
                full.chmod(mode)
                result = self.run_build()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(full.read_text(), text)
                self.assertEqual(full.stat().st_mode & 0o777, mode)

    def test_missing_source_preserves_recognized_legacy_copy(self):
        full = self.data / 'hosts.full'
        original = '# ksu_adblock\n0.0.0.0 old.example.test\n'
        full.write_text(original)
        full.chmod(0o666)
        rev = self.data / 'build.rev'
        rev.write_text('131\n')
        self.hosts.write_text('old module data\n')
        (self.data / 'sources.conf').write_text('missing|1|Missing|https://offline.example.test/list\n')
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('升级离线来源缺失', result.stderr)
        self.assertEqual(full.read_text(), original)
        self.assertEqual(full.stat().st_mode & 0o777, 0o666)
        self.assertEqual(rev.read_text(), '131\n')
        self.assertEqual(self.hosts.read_text(), 'old module data\n')


if __name__ == '__main__':
    unittest.main()
