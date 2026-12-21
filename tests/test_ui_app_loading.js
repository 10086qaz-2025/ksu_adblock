// Isolated regression test: node tests/test_ui_app_loading.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(require('node:path').join(__dirname, '../webroot/index.html'), 'utf8');
const elements = new Map();
function $(s) {
  if (!elements.has(s)) elements.set(s, {value:'', disabled:true, innerHTML:'', textContent:'', classList:{add(){},remove(){}}, addEventListener(){}});
  return elements.get(s);
}
let resolveReads = {};
const writes = [];
const context = vm.createContext({$, console, Set, JSON, Object, Array, Promise, setTimeout, clearTimeout,
  localStorage:{getItem(k){return k==='ksu_apps_cache'?JSON.stringify({pk:['pkg.cached'],nm:{}}):'{}'},setItem(){}},
  DATA:'/data', MOD:'/mod', SH:'sh', LS:'learn',
  exec(cmd){writes.push(cmd);return Promise.resolve('')},
  execR(cmd){const match=cmd.match(/(excluded_apps|monitor_apps|skip_apps)\.txt/);if(!match)return Promise.resolve({code:0,out:'package:pkg.cached\n'});const file=match[0];return new Promise(resolve=>{resolveReads[file]=out=>resolve({code:0,out})})},
  ksu:{listPackages(){return '[]'},getPackagesInfo(){return '[]'}},
  tick:()=>Promise.resolve(), sleep:()=>Promise.resolve(), esc:x=>x,
  document:{querySelector(){return null},querySelectorAll(){return []}}, renderCands(){}, toast(){}, busy:(_b,f)=>f(), b64:x=>x,
  adb:{status:async()=>''}, refresh:async()=>{}, ask:async()=>true
});
const start=html.indexOf('let APPS=[],APPS_LOADED=false');
const end=html.indexOf('// 「应用排除」', start);
assert(start>=0 && end>start);
vm.runInContext(html.slice(start,end),context);
const handlers=[['sApps','// ---- 应用广告监控 ----'],['sMon',"$('#bScan').onclick"],['sSkip','// 规则集：来源二选一']];
for(const [id,marker] of handlers){
  const a=html.indexOf(`$('#${id}').onclick=`);
  let b=marker?html.indexOf(marker,a):html.indexOf('\n});',a)+4;
  assert(a>=0 && b>a, id);
  vm.runInContext(html.slice(a,b),context);
}
(async()=>{
  const loading=vm.runInContext('loadApps()',context);
  assert.equal($('#sApps').disabled,true);
  assert.doesNotMatch($('#apps').innerHTML,/data-p=/, 'cache must not show editable unchecked rows before selections load');
  for(const id of ['sApps','sMon','sSkip']) await $('#'+id).onclick({currentTarget:$('#'+id)});
  await Promise.resolve();
  assert.deepEqual(writes,[], 'no save/clear while reads are pending');
  resolveReads['excluded_apps.txt']('pkg.cached\n');
  resolveReads['monitor_apps.txt']('pkg.mon\n');
  resolveReads['skip_apps.txt']('pkg.skip\n');
  // Stop the package fallback commands from blocking the test.
  context.exec=(cmd)=>{writes.push(cmd);return Promise.resolve('package:pkg.cached\n')};
  await loading;
  assert.equal($('#sApps').disabled,false);
  assert.match($('#apps').innerHTML,/data-p="pkg.cached" checked/);
  assert.equal(vm.runInContext('MON.has("pkg.mon") && SKIP.has("pkg.skip")',context),true);
  vm.runInContext('EXC.add("pkg.new")',context);
  await $('#sApps').onclick({currentTarget:$('#sApps')});
  assert(writes.some(x=>x.includes('pkg.cached\npkg.new\n')),'save retains loaded and newly selected packages');
  const packages=Array.from({length:100},(_,i)=>`pkg.test${i}`);
  const batches=[];
  context.ksu.listPackages=kind=>JSON.stringify(kind==='user'?packages:['com.tencent.mm']);
  context.ksu.getPackagesInfo=raw=>{
    const batch=JSON.parse(raw);batches.push(batch);
    return JSON.stringify(batch.map(packageName=>({packageName,appLabel:'Name '+packageName})));
  };
  vm.runInContext('APPS_LOADED=false',context);
  await vm.runInContext('loadApps()',context);
  assert.equal(batches.flat().length,40,'bound synchronous label lookups per load');
  assert(!batches.flat().includes('com.tencent.mm'),'built-in name needs no lookup');
  assert(!writes.some(x=>x.includes('appnames.sh all')),'never launch a full dumpsys name scan');
  assert.equal(vm.runInContext('EXC.has("pkg.new")',context),true,'refresh keeps user selections');
  const beforeFallback=writes.length;
  delete context.ksu.getPackagesInfo;
  vm.runInContext('APPS_LOADED=false',context);
  await vm.runInContext('loadApps()',context);
  const fallback=writes.slice(beforeFallback).filter(x=>x.includes('appnames.sh'));
  assert.equal(fallback.length,1);
  assert.match(fallback[0],/appnames\.sh get (\S+\s+){7}\S+$/,'fallback is limited to eight packages');
  assert(!fallback[0].includes('appnames.sh all'));
  const cursor={};
  context.localStorage.getItem=k=>k==='ksu_apps_cache'?JSON.stringify({pk:['pkg.cached'],nm:{}}):(cursor[k]||'{}');
  context.localStorage.setItem=(k,v)=>{if(k==='ksu_names_cursor')cursor[k]=v};
  const scans=[];
  context.exec=cmd=>{if(cmd.includes('appnames.sh get '))scans.push(cmd);return Promise.resolve('')};
  for(let i=0;i<2;i++){vm.runInContext('APPS_LOADED=false',context);await vm.runInContext('loadApps()',context)}
  assert.equal(scans.length,2);assert.notEqual(scans[0],scans[1],'unresolved packages rotate rather than starving later apps');
  const cached=at=>JSON.stringify({at,pk:['pkg.cached','android'],nm:{},sys:['android']});
  let storage=cached(Date.now()),queries=0,readCount=0;
  context.localStorage.getItem=k=>k==='ksu_apps_cache'?storage:'{}';
  context.localStorage.setItem=()=>{};
  context.execR=async cmd=>{
    if(cmd.includes('excluded_apps.txt')){readCount++;return {code:0,out:'pkg.cached\npkg.unlisted\n'}}
    if(cmd.includes('monitor_apps.txt')||cmd.includes('skip_apps.txt'))return {code:0,out:''};
    return {code:0,out:'package:pkg.live\n'};
  };
  context.ksu.listPackages=()=>{queries++;return '["pkg.live"]'};
  vm.runInContext('APPS=[]; APPS_LOADED=false; APP_SETS_INITIALIZED=false',context);
  await vm.runInContext('loadApps()',context);
  assert.equal(readCount,1,'selections read from backend before cache');
  assert.equal(queries,0,'fresh cache avoids package scan');
  assert.equal($('#sApps').disabled,true,'cache is read only');
  assert.match($('#apps').innerHTML,/pkg.cached[^]*checked disabled/);
  assert.match($('#apps').innerHTML,/data-p="android"/,'system android package survives cache validation');
  assert.equal(vm.runInContext('EXC.has("pkg.unlisted")',context),true);
  context.exec=async cmd=>{writes.push(cmd);return ''};
  context.ksu.listPackages=()=>{throw Error('offline')};
  context.execR=async()=>{throw Error('timeout')};
  const beforeFailure=$('#apps').innerHTML;
  await vm.runInContext('loadApps(true)',context);
  assert.equal($('#apps').innerHTML,beforeFailure,'failed sync preserves visible cache');
  assert.equal($('#sApps').disabled,true,'failed sync blocks save');
  const beforeWrite=writes.length;
  await $('#sApps').onclick({currentTarget:$('#sApps')});
  assert.equal(writes.length,beforeWrite,'failed sync cannot write');
  context.ksu.listPackages=kind=>kind==='system'?'["android"]':'["pkg.live"]';
  await vm.runInContext('loadApps(true)',context);
  assert.equal($('#sApps').disabled,false,'successful manual sync enables save');
  assert.match($('#apps').innerHTML,/data-p="pkg.live"[^>]*>/);
  assert.match($('#apps').innerHTML,/data-p="android"/,'live sync accepts Android system package');
  vm.runInContext('EXC.add("pkg.live")',context);
  await $('#sApps').onclick({currentTarget:$('#sApps')});
  assert(writes.some(x=>x.includes('pkg.cached\npkg.unlisted\npkg.live\n')),'save after sync retains unlisted selections');
  vm.runInContext('APP_LIST_AT=Date.now()-300001',context);
  const expiredWrites=writes.length;
  await $('#sApps').onclick({currentTarget:$('#sApps')});
  assert.equal(writes.length,expiredWrites,'expired live list must not authorize a write');
  assert.equal($('#sApps').disabled,true);
  assert(vm.runInContext('EXC.has("pkg.live")',context),'expiry retains unsaved selections');
  await vm.runInContext('loadApps(true)',context);
  assert(vm.runInContext('EXC.has("pkg.live")',context),'manual sync retains unsaved selections');
  let release;
  context.execR=cmd=>cmd.includes('pm list packages')?new Promise(r=>{release=r}):Promise.resolve({code:0,out:''});
  context.ksu.listPackages=()=>{throw Error('offline')};
  const pending=vm.runInContext('loadApps(true)',context);
  await vm.runInContext('loadApps(true)',context);
  assert.equal($('#sApps').disabled,true,'concurrent sync cannot enable writes');
  release({code:1,out:''});await pending;
  assert.equal($('#sApps').disabled,true,'failed concurrent sync stays read only');
  assert(vm.runInContext('EXC.has("pkg.live")',context),'failed sync retains user edits');
  for(const invalid of [cached(Date.now()-300001),cached(Date.now()+10000),'{bad',JSON.stringify({at:Date.now(),pk:['bad;cmd'],nm:{},sys:[]}),JSON.stringify({at:Date.now(),pk:['pkg.cached'],nm:{'pkg.cached':'a'.repeat(257)},sys:[]}),JSON.stringify({at:Date.now(),pk:Array.from({length:10001},(_,i)=>'pkg.x'+i),nm:{},sys:[]})]){
    storage=invalid;queries=0;
    context.ksu.listPackages=()=>{queries++;return '["pkg.live"]'};
    vm.runInContext('APPS=[]; APPS_LOADED=false',context);
    await vm.runInContext('loadApps()',context);
    assert(queries>0,'expired, future or corrupt cache must not be used');
    assert.equal(vm.runInContext('EXC.has("pkg.unlisted")',context),true,'unlisted selection survives refresh');
  }
  let snapshotReads=0;queries=0;
  context.localStorage.getItem=()=>'';
  context.execR=async cmd=>{
    if(cmd.includes('appsnapshot.sh read')){snapshotReads++;return {code:0,out:'freshness=fresh\napps_snapshot=v1\ntime\t'+Math.floor(Date.now()/1000)+'\nboot\tabc-123\nsystem\tandroid\nuser\tpkg.snapshot\nend\t2\n'}};
    if(cmd.includes('excluded_apps.txt'))return {code:0,out:'pkg.snapshot\n'};
    if(cmd.includes('monitor_apps.txt')||cmd.includes('skip_apps.txt'))return {code:0,out:''};
    throw Error('unexpected');
  };
  context.ksu.listPackages=()=>{queries++;throw Error('snapshot must not scan')};
  vm.runInContext('APPS=[]; APPS_LOADED=false; APP_SETS_INITIALIZED=false; APP_LIST_AT=0',context);
  await vm.runInContext('loadApps()',context);
  assert.equal(snapshotReads,1);assert.equal(queries,0);assert.equal($('#sApps').disabled,true);
  assert.match($('#apps').innerHTML,/pkg.snapshot[^]*checked disabled/);
  assert.equal(vm.runInContext('APP_SETS_READY',context),false,'后台摘要不得授权保存');
  console.log('app loading regression: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
