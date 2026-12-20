// node tests/test_ui_prefetch.js
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const job=html.slice(html.indexOf('  const AJ_DONE={},AJ_RUN={};'),html.indexOf('  window.__tabHooks=window.__tabHooks||{};'));
const sources=html.slice(html.indexOf('  let sourcesLoading=null;'),html.indexOf('  window.__tabHooks.home='));
assert(job.includes('const runJob=')&&sources.includes('__tabHooks.rules='));
assert(!html.includes("if(document.hidden||curTab!=='home')return;\n    await window.__tabHooks.rules()"),'no automatic home prefetch');
let sourceCalls=0,ruleCalls=0,resolveSource,rejectSource,resolveRule;
const c=vm.createContext({Promise,sourceSyncPending:null,window:{__tabHooks:{}},
  showSourceCache(){return sourceCalls===2},
  syncSources(){sourceCalls++;return new Promise((resolve,reject)=>{resolveSource=resolve;rejectSource=reject})},
  APP_JOBS:{rules(){ruleCalls++;return new Promise(r=>resolveRule=r)}}});
vm.runInContext(job+'\n'+sources,c);
(async()=>{
  assert.equal(sourceCalls,0,'rules are loaded only on demand');
  const first=c.window.__tabHooks.rules(),shared=c.window.__tabHooks.rules();
  assert.equal(sourceCalls,1,'simultaneous navigation shares source read');
  rejectSource(new Error('read failed'));await Promise.all([first,shared]);
  const retry=c.window.__tabHooks.rules();
  assert.equal(sourceCalls,2,'failed read can be retried');
  resolveSource();await retry;
  await c.window.__tabHooks.rules();
  assert.equal(sourceCalls,2,'completed source read is reused');
  vm.runInContext("runJob('rules');runJob('rules')",c);
  assert.equal(ruleCalls,1,'app rule job has one in-flight read');
  resolveRule();
  console.log('UI demand scheduling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
