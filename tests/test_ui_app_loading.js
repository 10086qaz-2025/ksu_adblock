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
  execR(cmd){const file=cmd.match(/(excluded_apps|monitor_apps|skip_apps)\.txt/)[0];return new Promise(resolve=>{resolveReads[file]=out=>resolve({code:0,out})})},
  ksu:{listPackages(){return '[]'},getPackagesInfo(){return '[]'}},
  tick:()=>Promise.resolve(), sleep:()=>Promise.resolve(), esc:x=>x,
  document:{querySelector(){return null}}, renderCands(){}, toast(){}, busy:(_b,f)=>f(), b64:x=>x,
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
  assert.equal($('#apps').innerHTML,'', 'cache must not show editable unchecked rows before selections load');
  for(const id of ['sApps','sMon','sSkip']) await $('#'+id).onclick({currentTarget:$('#'+id)});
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
  console.log('app loading regression: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
