// Run the actual source change handler with a mocked DOM and bridge.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '../webroot/index.html'), 'utf8');
const start = html.indexOf("$('#src').addEventListener('change',");
const end = html.indexOf("$('#tEn').addEventListener('change',", start);
assert(start >= 0 && end > start, 'source change handler not found');
const source = html.slice(start, end);

async function run({id, checked, confirm = true, rebuild = {code: 0, out: 'Rules: 10'}}) {
  const events = [], messages = [];
  let handler;
  const target = {dataset: {id, c: '10'}, checked, disabled: false};
  const context = {
    $: selector => {
      assert.equal(selector, '#src');
      return {addEventListener: (event, fn) => { assert.equal(event, 'change'); handler = fn; }};
    },
    SRC: {}, SH: 'sh mocked', __toastSeq: 0,
    ask: async text => { events.push(['ask', text]); return confirm; },
    adb: {sourceSet: async (...args) => { events.push(['sourceSet', ...args]); }},
    execR: async command => {
      events.push(['execR', command]);
      assert.equal(command, 'sh mocked rebuild');
      if (rebuild instanceof Error) throw rebuild;
      return rebuild;
    },
    toast: (text, tone) => { messages.push({text, tone}); },
    pillOn: () => {}, pillOff: () => {}, paint: async () => {},
    refresh: async () => {}, loadSources: async () => {},
  };
  vm.runInNewContext(source, context);
  assert.equal(typeof handler, 'function');
  await handler({target});
  return {events, messages, target};
}

(async () => {
  for (const id of ['xsof', 'monitor']) {
    const cancelled = await run({id, checked: true, confirm: false});
    assert.match(cancelled.events[0][1], /反诈/);
    assert.match(cancelled.events[0][1], /联网/);
    assert.deepEqual(cancelled.events.map(e => e[0]), ['ask']);
    assert.equal(cancelled.target.checked, false);

    const failed = await run({id, checked: true, rebuild: {code: 1, out: 'rebuild-failed'}});
    assert.deepEqual(failed.events.map(e => e[0]), ['ask', 'sourceSet', 'execR']);
    assert.deepEqual(failed.events[1], ['sourceSet', id, 1]);
    assert.equal(failed.target.checked, true);
    assert(failed.messages.some(m => m.tone === 'warn' && /已保存/.test(m.text) && /未完成|未确认/.test(m.text)));

    const timeout = await run({id, checked: true, rebuild: new Error('timeout')});
    assert.equal(timeout.target.checked, true);
    assert(timeout.messages.some(m => m.tone === 'warn' && /已保存/.test(m.text) && /未知/.test(m.text)));

    const closed = await run({id, checked: false});
    assert.deepEqual(closed.events[1], ['sourceSet', id, 0]);
    assert.equal(closed.target.checked, false);
    assert(closed.messages.some(m => m.tone === 'warn' && /实际挂载和联网状态仍需确认/.test(m.text)));
  }
  console.log('source toggle safety tests passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
