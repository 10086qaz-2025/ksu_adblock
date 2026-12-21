// Isolated application-page scheduling regression.
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('  const APP_JOBS={');
const end=html.indexOf('  // sessionStorage 的恢复',start);
assert(start>=0 && end>start);
let frames=[],calls=[],finishRules;
const els={};
const c={window:{requestAnimationFrame:cb=>frames.push(cb)},document:{hidden:false,addEventListener(){}},curTab:'home',MOD:'/module',setTimeout,
  $:id=>els[id]||=({dataset:{}}),sleep:()=>Promise.resolve(),busy:(_el,fn)=>fn(),toast:(...x)=>calls.push(['toast',...x]),
  execR:(cmd,ms)=>{calls.push([cmd,ms]);return Promise.reject(Error('timeout'))},
  loadSkipRules:()=>{calls.push(['rules']);return new Promise(r=>finishRules=r)}};
for(const name of ['apkRefresh','skipControlStatus','monStatus','loadCands','skipStatus','splashStatus','observeStatus','loadObserve','sysStatus','impStatus','plStatus','fwStatus'])
  c[name]=()=>{calls.push([name]);return Promise.resolve()};
vm.createContext(c);vm.runInContext(html.slice(start,end),c);
const frame=()=>{const f=frames;frames=[];f.forEach(cb=>cb())};
const flush=()=>new Promise(r=>setImmediate(r));
(async()=>{
  c.curTab='apps';c.window.__tabHooks.apps();frame();frame();await flush();
  assert.deepEqual(calls,[['sh /module/scripts/appstatus_snapshot.sh read',6000]],'entry has exactly one snapshot shell');
  calls=[];
  const pending=els['#appsStatusRefresh'].onclick({currentTarget:{}});
  assert.deepEqual(calls,[['rules']],'live checks only run after click');
  c.curTab='home';finishRules();await pending;
  assert.deepEqual(calls.map(x=>x[0]),['rules','toast'],'manual refresh stops after leaving');
  assert.match(calls[1][1],/中断/);
  calls=[];c.curTab='apps';
  const full=els['#appsStatusRefresh'].onclick({currentTarget:{}});finishRules();await full;
  assert.deepEqual(calls.map(x=>x[0]),['rules','apkRefresh','skipControlStatus','monStatus','loadCands','skipStatus','splashStatus','observeStatus','loadObserve','sysStatus','impStatus','plStatus','fwStatus',"sh '/module/scripts/spawn.sh' /dev/null sh '/module/scripts/appstatus_snapshot.sh' refresh",'toast']);
  const boot=html.indexOf('const bootWork=new Promise(resolve=>setTimeout(resolve,0))');
  const hooks=html.indexOf('window.__tabHooks.rules=',boot);
  const afterBoot=html.indexOf('}});',boot);
  assert(boot>=0 && afterBoot<hooks,'tab hook registration is not inside awaited startup work');
  console.log('boot scheduling regression: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
