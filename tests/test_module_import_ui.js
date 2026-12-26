const fs = require('fs');
const vm = require('vm');
const assert = require('assert');
const path = require('path');
const html = fs.readFileSync(path.join(__dirname, '../webroot/index.html'), 'utf8');
const start = html.indexOf('async function impStatus()');
const end = html.indexOf('// ---- 本地广告路径锁定 ----', start);
assert(start >= 0 && end > start);

async function run(button, responses) {
  const elements = {};
  const calls = [], messages = [];
  const selected = ['fixture-module'];
  const box = {querySelectorAll: () => selected.map(id => ({dataset: {importId: id}})), textContent: '', innerHTML: ''};
  elements['#implist'] = box;
  elements['#impApply'] = {};
  elements['#impClear'] = {};
  elements['#impstat'] = {};
  elements['#impResults'] = {};
  elements['#impScan'] = {};
  const context = {
    $: k => elements[k] ||= {}, IM: 'IMPORT', SH: 'BUILD', __op: null,
    busy: async (_button, fn) => fn(), ask: async () => true,
    execR: async cmd => { if(cmd==='IMPORT scan')return {code:0,out:''};if(cmd==='IMPORT status copy')return {code:0,out:'imported=10\nsources=1'};if(cmd.startsWith('IMPORT status'))return {code:0,out:'imported=0\nsources=0'};calls.push(cmd); const r = responses.shift(); if (r instanceof Error) throw r; return r; },
    exec: async () => '', kv: () => ({}), esc: x => x,
    refresh: async () => {}, toast: (s, tone) => messages.push([s, tone]),
  };
  vm.runInNewContext(html.slice(start, end), context);
  await elements[button].onclick({currentTarget: elements[button]});
  return {calls, messages};
}

(async () => {
  for (const [button, cmd] of [['#impApply', "IMPORT apply-selected 'fixture-module'"], ['#impClear', 'IMPORT clear']]) {
    const r = await run(button, [{code: 1, out: ''}]);
    assert.deepStrictEqual(r.calls, [cmd]);
    assert.match(r.messages.at(-1)[0], /失败|未完成/);
  }
  for (const build of [{code: 1, out: ''}, {code: 0, out: 'apply-deferred\n'}, new Error('timeout')]) {
    const r = await run('#impApply', [{code: 0, out: 'imported=10\n'}, build]);
    assert.deepStrictEqual(r.calls, ["IMPORT apply-selected 'fixture-module'", 'BUILD rebuild']);
    assert.doesNotMatch(r.messages.at(-1)[0], /并生效/);
  }
  const r = await run('#impClear', [{code: 0, out: 'cleared\n'}, {code: 0, out: 'Rules: 10\n'}]);
  assert.match(r.messages.at(-1)[0], /已删除净网导入副本/);
  console.log('module import UI tests passed');
})().catch(e => { console.error(e); process.exitCode = 1; });
