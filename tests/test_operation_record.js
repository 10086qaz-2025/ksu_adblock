// Exercise the actual recorder with a serialized, transactional IndexedDB simulation.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../webroot/index.html'), 'utf8');
const start = html.indexOf('const opRecord=(()=>{');
const end = html.indexOf("\n$('#tOpRecord').onchange", start);
assert(start >= 0 && end > start);
function fakeIDB() {
  let state, chain = Promise.resolve();
  const control = {fail: false};
  const db = {
    objectStoreNames: {contains: () => true}, createObjectStore() {}, close() {},
    transaction() {
      const tx = {};
      let startTransaction;
      const ready = new Promise(r => { startTransaction = r; });
      const previous = chain;
      chain = previous.then(() => ready);
      let value, pending, aborted = false;
      tx.objectStore = () => ({
        get() {
          const req = {};
          previous.then(() => setImmediate(() => {
            if (control.fail) { if (tx.onerror) tx.onerror(); startTransaction(); return; }
            value = state === undefined ? undefined : structuredClone(state);
            req.result = value;
            if (req.onsuccess) req.onsuccess();
            setImmediate(() => {
              if (!aborted) { if (pending !== undefined) state = structuredClone(pending); if (tx.oncomplete) tx.oncomplete(); }
              startTransaction();
            });
          }));
          return req;
        },
        put(v) { if (control.fail) throw Error('quota'); pending = structuredClone(v); }
      });
      tx.abort = () => { aborted = true; if (tx.onabort) tx.onabort(); };
      return tx;
    }
  };
  return {control, indexedDB: {open() { const req = {}; setImmediate(() => {req.result = db; if (req.onsuccess) req.onsuccess();}); return req; }}};
}
function create(indexedDB) {
  const nodes = {opRecordStatus:{}, tOpRecord:{}};
  const document = {getElementById: id => nodes[id] || null, addEventListener() {}};
  const context = vm.createContext({window:{indexedDB}, document, setTimeout, clearTimeout});
  const rec = vm.runInContext(html.slice(start,end) + '\nopRecord', context);
  return {rec,nodes};
}
(async () => {
  const idb = fakeIDB(), a = create(idb.indexedDB), b = create(idb.indexedDB);
  assert.equal((await a.rec.export()).enabled, false);
  assert.equal((await b.rec.export()).enabled, false);
  const first = await a.rec.takeConsentPrompt();
  assert.equal(first, 0); assert.equal(await b.rec.takeConsentPrompt(), null);
  a.rec.toast('已完成'); assert.equal((await a.rec.export()).text, '');
  // A late consent popup cannot overwrite a decision from another page.
  assert(await b.rec.setEnabled(false));
  assert(await a.rec.decideConsent(first,true));
  assert.equal((await a.rec.export()).enabled,false);
  const refused = create(idb.indexedDB);
  assert.equal((await refused.rec.export()).enabled,false);
  assert.equal(await refused.rec.takeConsentPrompt(),null);
  assert(await a.rec.setEnabled(true));
  const listeners={},source={contains:t=>t.isSource===true};
  a.rec.attach({getElementById:id=>id==='src'?source:null,addEventListener:(type,fn)=>{listeners[type]=fn}});
  listeners.change({isTrusted:true,target:{isSource:true,matches:s=>s.includes('data-id'),get dataset(){throw Error('must not read private data')}}});
  listeners.change({isTrusted:true,target:{isSource:false,matches:s=>s.includes('data-p'),get dataset(){throw Error('must not read private data')}}});
  a.rec.finish(a.rec.begin(), 'verify', 'confirmed');
  a.rec.toast('已完成');
  for (const sensitive of ['https://example.com/a', 'example.com 1.2.3.4', '/data/private com.example.app', 'token=secret', '任意私人应用名', '规则私密内容']) a.rec.toast(sensitive);
  let out = (await a.rec.export()).text;
  assert.match(out, /\tACTION\tverify:confirmed/);
  assert.match(out, /\tACTION\tsourceChange:intent/); assert.match(out, /\tACTION\tappChoice:intent/);
  assert.match(out, /\tTOAST\tcompleted/);
  assert.equal((out.match(/TOAST\tdynamic_hidden_other/g)||[]).length, 6);
  assert(!/example|secret|私人|规则私密|1\.2\.3\.4/.test(out));
  assert.match(await a.rec.text(), /自检  命令结果已确认/);
  const templates = {
    mount_unfinished:'挂载未完成，请核查挂载归属', mount_unknown:'挂载结果未知，请核查', blocking_unknown:'拦截状态未知，未执行挂载', blocking_disabled:'拦截开关未开启；未执行挂载',
    update_unknown:'更新结果未知，请查看日志；任务可能仍在运行', update_unfinished:'更新未完成；规则可能已部分改变，请查看日志', update_incomplete:'更新结果不完整，请查看日志并检查当前状态', update_partial_download:'部分规则源下载失败，可能保留了旧规则；请查看日志', update_busy:'已有更新任务或更新锁，请检查后再操作', update_exception:'更新结果未知，任务可能仍在运行或已部分改变；请查看日志和状态',
    source_sync_failed:'同步失败，请重试', source_stale:'规则源状态已过期，请先同步', app_list_stale:'应用列表未同步或已过期，请先同步', suspend_unknown:'暂停状态未知，未执行操作', suspend_unfinished:'暂停未完成，标记可能已更改；请核查挂载和跳过组件状态', suspend_mount_failed:'已记录暂停，但挂载没能卸掉，拦截仍在生效',
    component_sync_failed:'组件已安装，但规则同步失败，请稍后重试', component_icon_unknown:'组件已安装，桌面图标隐藏未确认', component_signature_incompatible:'签名不一致，旧组件已保留；处理前请备份并确认卸载会清除数据和授权', firewall_enable_protected:'保护模式：规则归属未知，暂不自动启用', firewall_disable_protected:'保护模式：原规则和备份保留，请人工核查', firewall_backend_missing:'本机没有可用的防火墙后端（iptables / nft 都不行）', verify_problem:'自检发现需要处理的问题，见下方输出', verify_needs_check:'自检完成；未实测项目仍需核查'
  };
  for (const message of Object.values(templates)) a.rec.toast(message);
  a.rec.toast(templates.mount_unknown + ' token=secret');
  out=(await a.rec.export()).text;
  for (const id of Object.keys(templates)) assert(out.includes('\tTOAST\t'+id+'\n'));
  assert(out.endsWith('\tTOAST\tdynamic_hidden_other'));
  assert(!out.includes('secret'));
  for (const kind of ['ok','warn','bad','other']) a.rec.toast('私密内容',kind);
  a.rec.toast('安装失败：token=secret https://secret.example/xyz','bad');
  out=(await a.rec.export()).text;
  for (const kind of ['ok','warn','bad','other']) assert(out.includes('\tTOAST\tdynamic_hidden_'+kind));
  assert(out.includes('\tTOAST\tprefix_install_failed')); assert(!out.includes('私密内容')); assert(!out.includes('secret'));
  let stale = b.rec.begin();
  assert.equal(await a.rec.clear(), true);
  b.rec.finish(stale, 'update', 'confirmed');
  assert.equal((await b.rec.export()).text, '');
  assert.equal(b.rec.begin(), a.rec.begin()); // mismatch refreshed the cached generation
  assert.equal(await a.rec.setEnabled(false), true);
  stale = b.rec.begin();
  b.rec.finish(stale, 'update', 'unknown');
  const disabled = await b.rec.export();
  assert.equal(disabled.enabled, false); assert.equal(disabled.text, '');
  assert.equal(b.nodes.opRecordStatus.textContent,'日志已关闭');
  const c = create(idb.indexedDB); assert.equal((await c.rec.export()).enabled, false);
  assert.equal(await a.rec.setEnabled(true), true);
  const token = a.rec.begin();
  for(let i=0;i<205;i++) a.rec.finish(token,'update','unknown');
  out=(await a.rec.export()).text;
  assert.equal(out.split('\n').length,200);
  assert(out.split('\n').every(line => /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z\tACTION\tupdate:unknown$/.test(line)));
  const beforeClear = a.rec.begin();
  const clearing = a.rec.clear();
  a.rec.finish(beforeClear, 'repair', 'confirmed');
  assert(await clearing); assert.equal((await a.rec.export()).text,'');
  idb.control.fail=true;
  a.rec.toast('已完成');
  assert.equal((await a.rec.export()).available,false);
  assert.equal(a.nodes.opRecordStatus.textContent,'日志不可用');
  assert.equal(await a.rec.clear(),false);
  const unsupported=create(undefined);
  assert.equal((await unsupported.rec.export()).available,false);
  assert.equal(unsupported.nodes.opRecordStatus.textContent,'日志不可用');
  const acceptDB=fakeIDB(), accepted=create(acceptDB.indexedDB);
  const acceptToken=await accepted.rec.takeConsentPrompt();
  assert.equal((await accepted.rec.export()).enabled,false);
  assert(await accepted.rec.decideConsent(acceptToken,true));
  assert.equal((await accepted.rec.export()).enabled,true);
  const acceptedAgain=create(acceptDB.indexedDB);
  assert.equal((await acceptedAgain.rec.export()).enabled,true);
  assert.equal(await acceptedAgain.rec.takeConsentPrompt(),null);
  const rejectDB=fakeIDB(), rejected=create(rejectDB.indexedDB);
  const rejectToken=await rejected.rec.takeConsentPrompt();
  assert(await rejected.rec.decideConsent(rejectToken,false));
  assert.equal((await rejected.rec.export()).enabled,false);
  const rejectedAgain=create(rejectDB.indexedDB);
  assert.equal((await rejectedAgain.rec.export()).enabled,false);
  assert.equal(await rejectedAgain.rec.takeConsentPrompt(),null);
  let closed=false;
  const blocked=create({open(){const req={};setImmediate(()=>{req.onblocked();req.result={close(){closed=true}};req.onsuccess()});return req}});
  assert.equal((await blocked.rec.export()).available,false);
  assert.equal(blocked.nodes.opRecordStatus.textContent,'日志不可用');
  assert(closed);
  const stalled=create({open(){return {}}});
  assert.equal((await stalled.rec.export()).available,false);
  assert.equal(stalled.nodes.opRecordStatus.textContent,'日志不可用');
  assert.match(html,/未知提示绝不进入存储/);
  for (const feature of ['update','verify','repair']) assert(html.includes(`opRecord.finish(recordToken,'${feature}','intent')`));
  assert.match(html,/if\(!await ask\('清空本机操作记录？'\)\)return/);
  console.log('operation record tests passed (simulated IndexedDB)');
})().catch(e=>{console.error(e);process.exitCode=1});
