const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('function renderHomeReadback('),b=html.indexOf('  // 顺便检查有没有别的模块',a);assert(a>=0&&b>a);
let response={code:1,out:''},saved=0;const nodes={};
const c=vm.createContext({SH:'adblock',HOMEK:{rules:'old'},F:{auto:true,warn:'warning'},
  execR:async()=>response,kv:s=>Object.fromEntries(s.split('\n').filter(x=>x.includes('=')).map(x=>x.split('='))),
  localStorage:{setItem(){saved++}},$:s=>nodes[s]||(nodes[s]={style:{},dataset:{}}),countUp(){},
  syncSuspendUi:()=>{},
  homeStatusDisplay:()=>({active:false,stale:false,paused:false,disabledMounted:false,label:'状态待确认'})});
vm.runInContext(html.slice(a,b)+'\n}',c);
(async()=>{
  await assert.rejects(c.refresh(),/不完整/);assert.equal(saved,0);
  response={code:0,out:'enabled=1\nrules=100\n'};await assert.rejects(c.refresh(),/不完整/);assert.equal(saved,0);
  response={code:0,out:'enabled=1\nrules=100\nlive=100\nmounted=1\npaused=0\nsuspended=0\nhosts_match=0\nhosts_prepared=0\n'};
  await c.refresh();assert.equal(saved,1);
  assert.equal(nodes['#homeLive'].textContent,'100');
  assert.match(nodes['#homeHeadline'].textContent,/还没用上/,'相同条数不能掩盖字节差异');
  assert.match(nodes['#homeReadback'].textContent,/还没备好/);
  assert.equal(nodes['#bMount'].hidden,true);
  assert.equal(nodes['#bRepair'].hidden,true);
  assert.equal(nodes['#hostsStageRow'].hidden,true);
  assert.equal(nodes['#bHostsReadback'].hidden,false);
  assert.match(nodes['#homeSummary'].textContent,/暂时不能确定/);
  response.out+='hosts_mount_hint=old-module-file\n';
  await c.refresh();assert.match(nodes['#homeSummary'].textContent,/净网上一份旧规则/);
  response.out+='auto=1\n';nodes['#tEn'].dataset.toggleLock='1';nodes['#tAuto'].dataset.toggleLock='1';
  await c.refresh();assert.equal(nodes['#tEn'].disabled,true);assert.equal(nodes['#tAuto'].disabled,true);
  delete nodes['#tEn'].dataset.toggleLock;delete nodes['#tAuto'].dataset.toggleLock;
  await c.refresh();assert.equal(nodes['#tEn'].disabled,false);assert.equal(nodes['#tAuto'].disabled,false);
  console.log('home refresh validation: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
