// Exercise the real WebUI function against a wholly in-memory shell simulator.
// No commands are executed and no /data paths are accessed.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../webroot/index.html'), 'utf8');
const start = html.indexOf('async function saveRuleSet(');
const end = html.indexOf('\nlet RULESET=', start);
assert(start >= 0 && end > start);

function harness(opts = {}) {
  const files = new Map(), added = [], messages = [], commands = [];
  let writes = 0, refreshes = 0, sequence = 0;
  const ctx = vm.createContext({
    DATA: '/virtual', MOD: '/virtual-module', SR: 'mock-apply', CURSRC: '',
    Date: opts.fixed ? {now: () => 1} : Date,
    Math: opts.fixed ? Object.assign(Object.create(Math), {random: () => 0.5}) : Math,
    b64: s => Buffer.from(s, 'utf8').toString('base64'),
    toast: (...x) => messages.push(x), $: () => null,
    rulesLoad: async () => { refreshes++; }, skipStatus: async () => {}, apkRefresh: async () => {},
    exec: async cmd => {
      commands.push(cmd);
      if (cmd.startsWith('rm -f ')) {
        for (const f of cmd.slice(6).split(' ')) files.delete(f);
      }
      return '';
    },
    execR: async cmd => {
      commands.push(cmd);
      let m;
      if (cmd === 'umask 077; mkdir -p /virtual && mktemp /virtual/.imp.XXXXXXXXXX') {
        if (opts.createFail) return {code: 1, out: ''};
        const file = '/virtual/.imp.' + (++sequence).toString().padStart(10, '0');
        files.set(file, '');
        if (opts.barrier) await opts.barrier();
        return {code: 0, out: file + '\n'};
      }
      if (cmd.startsWith('rm -f ')) { for (const f of cmd.slice(6).split(' ')) files.delete(f); return {code:0,out:''}; }
      if (cmd === 'mock-apply apply') return {code: opts.applyFail?1:0,out:''};
      if ((m = cmd.match(/^printf '%s' '([A-Za-z0-9+/=]*)' >> (\S+)$/))) {
        writes++;
        if (opts.writeFail === writes) return {code: 1, out: ''};
        files.set(m[2], (files.get(m[2]) || '') + m[1]);
        return {code: 0, out: ''};
      }
      m = cmd.match(/^\[ "\$\(wc -c < (\S+)\)" -eq (\d+) \] && base64 -d \S+ > (\S+) && sh \S+\/scripts\/skiprules.sh add (\S+) 'b64:([^']*)' < \S+$/);
      assert(m, 'unexpected command: ' + cmd);
      const b = files.get(m[1]) || '';
      if (b.length !== Number(m[2])) return {code: 1, out: ''};
      if (opts.decodeFail) { files.set(m[3], 'partial'); return {code: 1, out: ''}; }
      const body = Buffer.from(b, 'base64').toString('utf8');
      files.set(m[3], body);
      added.push({body, src: m[4], name: Buffer.from(m[5], 'base64').toString()});
      return {code: 0, out: 'ok\nadded:r' + added.length + ':1\n'};
    }
  });
  vm.runInContext(html.slice(start, end), ctx);
  return {ctx, files, added, messages, commands, get refreshes() { return refreshes; }};
}
(async () => {
  {
    const h = harness(), lines = ['com.example|' + '跳'.repeat(50000)];
    await h.ctx.saveRuleSet(lines, 'jtj', "大'规则", false);
    assert(Buffer.byteLength(lines[0]) > 128 * 1024);
    assert.equal(h.added[0].body, lines[0] + '\n');
    assert.equal(h.added[0].name, "大'规则");
    assert(h.commands.filter(c => c.startsWith('printf ')).length > 8);
    assert(h.commands.every(c => c.length < 17000));
    assert.equal(h.files.size, 0);
    console.log('OK >128KB payload, chunking and cleanup');
  }
  for (const [label, opts] of [['create', {createFail:true}], ['write', {writeFail:2}], ['decode', {decodeFail:true}]]) {
    const h = harness(opts);
    await h.ctx.saveRuleSet(['a|' + 'x'.repeat(20000)], 'jtj', 'name', true);
    assert.equal(h.added.length, 0, label);
    assert.equal(h.files.size, 0, label);
    assert.equal(h.refreshes, 0, label);
    assert.match(h.messages[0][0], /保存失败/, label);
    console.log('OK ' + label + ' failure leaves no temporary files or add');
  }
  {
    const h = harness();
    await Promise.all([h.ctx.saveRuleSet(['a|one'], 'jtj', 'one', false), h.ctx.saveRuleSet(['b|two'], 'jtj', 'two', false)]);
    assert.deepEqual(h.added.map(x => x.body).sort(), ['a|one\n', 'b|two\n']);
    assert.equal(h.files.size, 0);
    console.log('OK concurrent distinct temporary names');
  }
  {
    let release, count = 0;
    const gate = new Promise(r => { release = r; });
    const h = harness({fixed:true, barrier: async () => { if (++count === 2) release(); await gate; }});
    await Promise.all([h.ctx.saveRuleSet(['a|one'], 'jtj', 'one', false), h.ctx.saveRuleSet(['b|two'], 'jtj', 'two', false)]);
    assert.equal(h.added.length, 2, 'mktemp must allocate unique files even with fixed clock and randomness');
    assert.equal(h.files.size, 0);
    console.log('OK concurrent imports with fixed clock and randomness');
  }
  {
    const h = harness({applyFail:true});
    await h.ctx.saveRuleSet(['a|one'], 'jtj', 'one', true);
    assert.equal(h.added.length, 1);
    assert(h.messages.some(m => /已保存，但重新启用失败/.test(m[0])));
    assert(!h.messages.some(m => /已导入并启用/.test(m[0])));
    console.log('OK explicit apply failure is reported');
  }
})().catch(e => { console.error(e); process.exitCode = 1; });
