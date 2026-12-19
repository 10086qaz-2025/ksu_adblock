// node tests/test_ui_prefetch.js
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const job=html.slice(html.indexOf('  const AJ_DONE={},AJ_RUN={};'),html.indexOf('  window.__tabHooks=window.__tabHooks||{};'));
const sources=html.slice(html.indexOf('  let sourcesLoading=null;'),html.indexOf('  window.__tabHooks.home='));
const prefetch=html.slice(html.indexOf('  setTimeout(async()=>{\n    if(document.hidden||curTab!==\'home\')return;'),html.indexOf('\n\n})();'));
assert(job.includes('const runJob=')&&sources.includes('__tabHooks.rules=')&&prefetch.includes('await window.__tabHooks.rules()'));
let sourceCalls=0,ruleCalls=0,resolveSource,resolveRule,timer;
const c=vm.createContext({Promise,window:{__tabHooks:{}},document:{hidden:false},curTab:'home',
  loadSources(){sourceCalls++;return new Promise(r=>resolveSource=r)},
  APP_JOBS:{rules(){ruleCalls++;return new Promise(r=>resolveRule=r)}},
  setTimeout(fn){timer=fn}});
vm.runInContext(job+'\n'+sources+'\n'+prefetch,c);
(async()=>{
  const background=timer();
  const click=c.window.__tabHooks.rules();
  assert.equal(sourceCalls,1,'prefetch and navigation share source read');
  resolveSource();await click;await Promise.resolve();await Promise.resolve();
  vm.runInContext("runJob('rules');runJob('rules')",c);
  assert.equal(ruleCalls,1,'app rule job has one in-flight read');
  resolveRule();await background;
  await c.window.__tabHooks.rules();
  assert.equal(sourceCalls,1,'completed source read is reused');
  c.document.hidden=true;await timer();
  assert.equal(sourceCalls,1,'hidden page does not prefetch');
  console.log('UI prefetch scheduling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
