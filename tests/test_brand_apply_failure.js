// Exercise the real applyBrand function with an isolated bridge and DOM stub.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '../webroot/index.html'), 'utf8');
const start = html.indexOf('async function applyBrand(');
const end = html.indexOf('async function saveList(', start);
assert(start >= 0 && end > start, 'applyBrand not found');
const source = html.slice(start, end);

async function run(state, result, expected, count, pending = false, refreshFails = false) {
  const messages = [], calls = [], commands = [];
  const ctx = {
    BRAND_SOURCES: ['xiaomi'], SRC: {}, SH: 'sh test', DATA: '/data/test',
    ask: async () => true, busy: async (_, fn) => fn(),
    adb: {brand: async () => 'xiaomi', sourceSet: async (...args) => calls.push(args)},
    execR: async command => {
      commands.push(command);
      if (command.endsWith(' sources')) return state;
      if (command.includes('brand.fetch.pending')) return {code: 0, out: ''};
      if (result instanceof Error) throw result;
      return result;
    },
    refresh: async () => {if(refreshFails)throw Error('refresh failed')}, loadSources: async () => {},
    toast: text => messages.push(text),
  };
  vm.createContext(ctx);
  vm.runInContext(source, ctx);
  await ctx.applyBrand({});
  assert.equal(calls.length, count);
  assert(messages.some(text => text.includes(expected)), JSON.stringify(messages));
  assert.equal(commands.filter(c => c.includes('brand.fetch.pending')).length, pending ? 1 : 0);
}

(async () => {
  const off = {code: 0, out: 'xiaomi|0|name|2'};
  const on = {code: 0, out: 'xiaomi|1|name|2'};
  for (const state of [
    {code: 1, out: ''}, {code: 0, out: ''},
    {code: 0, out: 'xiaomi|1|a|2\nxiaomi|0|b|2'},
    {code: 0, out: 'xiaomi|bad|a|2'},
  ]) await run(state, null, '未修改', 0);
  await run(off, {code: 1, out: ''}, '一键修复', 1, true);
  await run(on, {code: 1, out: 'rebuild-failed'}, '开关已保存', 1);
  for (const state of [off,on]) {
    for (const result of [{code:0,out:''},{code:0,out:'DONE'},{code:0,out:'✗ failed'},new Error('timeout')])
      await run(state, result, '未确认生效', 1, state===off, true);
    await run(state, {code: 0, out: 'apply-deferred'}, '应用已延后', 1);
  }
  await run(off, {code: 0, out: '当前规则数：42'}, '规则已生成', 1);
  await run(on, {code: 0, out: 'Rules: 42'}, '规则已生成', 1);
  console.log('brand apply failure tests passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
