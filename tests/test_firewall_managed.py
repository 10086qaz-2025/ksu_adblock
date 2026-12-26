import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CHAIN = 'KSUADB_UPLOAD_V1'
FOREIGN = '-A OUTPUT -p tcp -m tcp --dport 12345 -j ACCEPT'

NETFILTER = r'''
import json, os, sys
from pathlib import Path

tool = Path(sys.argv[0]).name
family = '6' if tool.startswith('ip6') else '4'
state = Path(os.environ['FAKE']) / family
chains, rules = json.loads(state.read_text())
if not tool.endswith('-restore'):
    print('-P OUTPUT ACCEPT')
    for chain in chains:
        print('-N', chain)
    for rule in rules:
        print(rule)
    raise SystemExit(0)
assert '--noflush' in sys.argv
if (state.parent / (family + '-fail')).exists():
    raise SystemExit(1)
cmds = sys.stdin.read().splitlines()
assert cmds[0] == '*filter' and cmds[-1] == 'COMMIT'
inject = state.parent / (family + '-inject')
if inject.exists():
    rules.append(inject.read_text())
    state.write_text(json.dumps([chains, rules]))
    inject.unlink()
for instruction in cmds[1:-1]:
    op, chain, *_ = instruction.split()
    if op == '-N':
        assert chain not in chains
        chains.append(chain)
    elif op == '-X':
        assert not any(r.startswith('-A ' + chain + ' ') or r.endswith(' -j ' + chain) for r in rules)
        chains.remove(chain)
    elif op == '-D':
        rules.remove('-A' + instruction[2:])
    elif op == '-F':
        rules = [r for r in rules if not r.startswith('-A ' + chain + ' ')]
    elif op == '-I':
        assert instruction.startswith('-I OUTPUT 1 ')
        rules.insert(0, instruction.replace('-I OUTPUT 1 ', '-A OUTPUT ', 1))
    elif op == '-A':
        rules.append(instruction)
    else:
        raise AssertionError(instruction)
state.write_text(json.dumps([chains, rules]))
'''


class FirewallManaged(unittest.TestCase):
    def setUp(self):
        import json

        self.json = json
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.data = self.root / 'data'
        self.data.mkdir()
        self.fake = self.root / 'fake'
        self.fake.mkdir()
        self.scripts = self.root / 'module' / 'scripts'
        self.scripts.mkdir(parents=True)
        for name in ('firewall_managed.sh', 'daemon_lock.sh'):
            shutil.copy(ROOT / 'scripts' / name, self.scripts / name)
        for tool in ('iptables', 'ip6tables', 'iptables-restore', 'ip6tables-restore'):
            dest = self.fake / tool
            dest.write_text('#!/usr/bin/env python3\n' + NETFILTER)
            dest.chmod(0o755)
        cmd = self.fake / 'cmd'
        cmd.write_text('#!/bin/sh\n[ "$*" = "package list packages -U --user 0" ] || exit 3\n'
                       '[ -p /proc/$$/fd/1 ] || exit 2\ncat "$FAKE/packages"\n')
        cmd.chmod(0o755)
        for family in '46':
            self.write_rules(family, [], [FOREIGN])
        self.packages('package:com.miui.guardprovider uid:10234', 'package:com.example.other uid:10235')
        self.state = self.data / 'firewall.managed.state'
        self.state.write_text('on\n')
        self.env = dict(os.environ, FAKE=str(self.fake), ADB_DATA=str(self.data), PATH=str(self.fake) + ':' + os.environ['PATH'])

    def packages(self, *entries):
        (self.fake / 'packages').write_text('\n'.join(entries) + '\n')

    def write_rules(self, family, chains, rules):
        (self.fake / str(family)).write_text(self.json.dumps([chains, rules]))

    def read_rules(self, family):
        return self.json.loads((self.fake / str(family)).read_text())

    def run_script(self, action):
        return subprocess.run(['sh', str(self.scripts / 'firewall_managed.sh'), action], env=self.env,
                              capture_output=True, text=True, timeout=10)

    def test_replaces_uid_and_removes_only_own_rules(self):
        first = self.run_script('reconcile')
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        for family in '46':
            chains, rules = self.read_rules(family)
            self.assertEqual(chains, [CHAIN])
            self.assertIn(FOREIGN, rules)
            self.assertEqual(sum('--uid-owner 10234 ' in s for s in rules), 2)
        self.packages('package:com.miui.guardprovider uid:10236', 'package:com.example.other uid:10234')
        status = self.run_script('status').stdout
        self.assertIn('ipv4=unconfirmed', status)
        result = self.run_script('reconcile')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for family in '46':
            _, rules = self.read_rules(family)
            self.assertNotIn('--uid-owner 10234 ', '\n'.join(rules))
            self.assertEqual(sum('--uid-owner 10236 ' in s for s in rules), 2)
        result = self.run_script('remove')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.state.read_text(), 'removed\n')
        for family in '46':
            self.assertEqual(self.read_rules(family), [[], [FOREIGN]])

    def test_shared_or_malformed_owner_retires_previous_rules(self):
        self.assertEqual(self.run_script('reconcile').returncode, 0)
        self.packages('package:com.miui.guardprovider uid:10234', 'package:com.example.other uid:10234')
        self.assertEqual(self.run_script('reconcile').returncode, 0)
        self.assertEqual(self.read_rules(4), [[], [FOREIGN]])
        self.packages('package:com.miui.guardprovider uid:10234')
        self.assertEqual(self.run_script('reconcile').returncode, 0)
        self.packages('Permission denied')
        self.assertNotEqual(self.run_script('reconcile').returncode, 0)
        self.assertEqual(self.read_rules(4), [[], [FOREIGN]])
        self.assertEqual(self.read_rules(6), [[], [FOREIGN]])

    def test_foreign_chain_with_same_name_is_never_removed(self):
        collision = [FOREIGN, f'-A {CHAIN} -j RETURN']
        self.write_rules(4, [CHAIN], collision)
        result = self.run_script('reconcile')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read_rules(4), [[CHAIN], collision])
        self.assertIn('ipv4=0', result.stdout)

    def test_partial_backend_is_not_reported_as_success(self):
        (self.fake / '6-fail').touch()
        result = self.run_script('reconcile')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('ipv4=1\nipv6=0', result.stdout)
        self.assertIn('settled=off', result.stdout)
        status = self.run_script('status').stdout
        self.assertIn('ipv4=off\nipv6=off', status)

    def test_no_chain_flush_if_a_foreign_rule_appears_after_snapshot(self):
        self.assertEqual(self.run_script('reconcile').returncode, 0)
        self.state.write_text('off\n')
        foreign = f'-A {CHAIN} -p tcp -m tcp --dport 12345 -j RETURN'
        (self.fake / '4-inject').write_text(foreign)
        result = self.run_script('reconcile')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(foreign, self.read_rules(4)[1])
        self.assertEqual(self.read_rules(6), [[], [FOREIGN]])
