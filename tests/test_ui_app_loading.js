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
  console.log('app loading regression: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
