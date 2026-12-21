// Exercise application-page snapshot scheduling with deterministic animation frames.
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), path = require('node:path');
const html = fs.readFileSync(path.join(__dirname, '../webroot/index.html'), 'utf8');
const start = html.indexOf('  const APP_JOBS={');
const end = html.indexOf('  // sessionStorage 的恢复', start);
assert(start >= 0 && end > start);
const source = html.slice(start, end);
async function flush() { for (let i = 0; i < 100; i++) await Promise.resolve(); }
async function run() {
  let frames = [], calls = [], result = Promise.reject(new Error('timeout'));
  result.catch(() => {});
  const els = {}, listeners = {};
  const ctx = {
    window: {requestAnimationFrame: f => frames.push(f)},
    document: {hidden: false, addEventListener: (name, f) => listeners[name] = f},
    curTab: 'home', MOD: '/module', $: id => els[id] ||= {dataset:{}}, sleep: () => Promise.resolve(), setTimeout,
    execR: (cmd, timeout) => { calls.push([cmd, timeout]); return result; },
    busy: (_el, fn) => fn(), toast: (...args) => calls.push(['toast', ...args]),
  };
  for (const name of ['loadSkipRules','apkRefresh','skipControlStatus','monStatus','loadCands','skipStatus','splashStatus','observeStatus','loadObserve','sysStatus','impStatus','plStatus','fwStatus'])
    ctx[name] = () => { calls.push([name]); return Promise.resolve(); };
  vm.createContext(ctx); vm.runInContext(source, ctx);
  const frame = () => { const now = frames; frames = []; now.forEach(f => f()); };
  ctx.curTab = 'apps'; ctx.window.__tabHooks.apps(); ctx.window.__tabHooks.apps();
  assert.equal(frames.length, 1, 'coalesce navigation');
  frame(); await flush(); assert.deepEqual(calls, [], 'no shell before second frame');
  ctx.curTab = 'home'; frame(); await flush();
  assert.deepEqual(calls, [], 'cancel stale navigation');
  ctx.curTab = 'apps'; ctx.window.__tabHooks.apps(); frame(); frame(); await flush();
  assert.deepEqual(calls, [['sh /module/scripts/appstatus_snapshot.sh read', 6000]], 'entry only reads snapshot');
  assert.match(els['#appsSnapshotInfo'].textContent, /状态未知/, 'timeout remains unknown');
  result=Promise.resolve({code:0,out:'freshness=fresh\nappstatus_snapshot=v1\ntime=1730000000\nboot=0123-abcd\nlearn_auto=1\nsplash_enabled=0\nsplash_legacy=0\nsplash_registered=2\nsplash_skipped=0\nskip_state=on\nskip_mode=independent\nsplash_chattr=unknown\nother=unknown\nend=1\n'});
  calls=[];ctx.window.__tabHooks.apps();frame();frame();await flush();
  assert.equal(calls.length,1);assert.match(els['#appsSnapshotInfo'].textContent,/仅供预览/);
  assert.match(els['#appsSnapshotInfo'].textContent,/其他状态未知/);
  assert.equal(els['#tAutoLearn'],undefined,'snapshot must not unlock write controls');
  calls=[];await els['#appsStatusRefresh'].onclick({currentTarget:els['#appsStatusRefresh']});
  assert(calls.some(x=>x[0]==='monStatus'));assert(calls.some(x=>x[0]==='sysStatus'));
  ctx.document.hidden = true; listeners.visibilitychange(); assert.equal(frames.length, 0);
  for (const id of ['tAutoLearn', 'skipToggle'])
    assert.match(html, new RegExp(`<input[^>]*id="${id}"[^>]*disabled`), `${id} initially disabled`);
  console.log('application page scheduler: OK');
}
run().catch(e => { console.error(e); process.exitCode = 1; });
