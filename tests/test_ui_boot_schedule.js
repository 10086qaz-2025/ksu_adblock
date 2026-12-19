// Isolated scheduling regression: node tests/test_ui_boot_schedule.js
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('  const APP_JOBS={');
const end=html.indexOf('  // sessionStorage 的恢复',start);
assert(start>=0 && end>start);
let finishRules;
const calls=[];
const context={window:{},document:{hidden:false},curTab:'apps',Promise,Object,
  sleep:()=>Promise.resolve(),
  loadSkipRules:()=>{calls.push('rules');return new Promise(r=>finishRules=r)}};
for(const name of ['apkRefresh','skipControlStatus','monStatus','loadCands','skipStatus','splashStatus','observeStatus','loadObserve','sysStatus','impStatus','plStatus','fwStatus','loadPlExc','loadPathlock']){
  context[name]=()=>{calls.push(name);return Promise.resolve()};
}
vm.createContext(context);
vm.runInContext(html.slice(start,end),context);
(async()=>{
  context.window.__tabHooks.apps();
  context.window.__tabHooks.apps();
  assert.deepEqual(calls,['rules'],'one in-flight bridge job, even on repeated entry');
  context.curTab='rules';
  finishRules();
  await context.window.__appsJobsRunning;
  assert.deepEqual(calls,['rules'],'do not start more work after leaving apps');
  context.curTab='apps';
  context.window.__tabHooks.apps();
  await context.window.__appsJobsRunning;
  assert(calls.includes('loadPathlock'),'remaining jobs resume on next visit');
  assert.equal(calls.filter(x=>x==='rules').length,1,'completed jobs are reused');
  const boot=html.indexOf('const bootWork=new Promise(resolve=>setTimeout(resolve,0))');
  const hooks=html.indexOf('window.__tabHooks.rules=',boot);
  const afterBoot=html.indexOf('}});',boot);
  assert(boot>=0 && afterBoot<hooks,'tab hook registration is not inside awaited startup work');
  console.log('boot scheduling regression: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
