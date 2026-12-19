const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function refresh(){'),b=html.indexOf('  // 顺便检查有没有别的模块',a);assert(a>=0&&b>a);
let response={code:1,out:''},saved=0;const nodes={};
const c=vm.createContext({SH:'adblock',HOMEK:{rules:'old'},F:{auto:true,warn:'warning'},
  execR:async()=>response,kv:s=>Object.fromEntries(s.split('\n').filter(x=>x.includes('=')).map(x=>x.split('='))),
  localStorage:{setItem(){saved++}},$:s=>nodes[s]||(nodes[s]={style:{}}),countUp(){},
  homeStatusDisplay:()=>({active:false,stale:false,paused:false,disabledMounted:false,label:'状态待确认'})});
vm.runInContext(html.slice(a,b)+'\n}',c);
(async()=>{
  await assert.rejects(c.refresh(),/不完整/);assert.equal(saved,0);
  response={code:0,out:'enabled=1\nrules=100\n'};await assert.rejects(c.refresh(),/不完整/);assert.equal(saved,0);
  response={code:0,out:'enabled=1\nrules=100\nlive=90\nmounted=1\npaused=0\nsuspended=0\n'};
  await c.refresh();assert.equal(saved,1);
  console.log('home refresh validation: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
