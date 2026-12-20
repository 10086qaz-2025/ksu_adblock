const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('function sourceReadOnly('),b=html.indexOf('// 以前这段写在 loadSources()',a);
assert(a>=0&&b>a);
const custom={dataset:{k:'custom_1'}},ghost={dataset:{b:'encoded'}};
const nodes={src:{innerHTML:'',querySelectorAll:s=>s==='.cdel'?[custom]:s==='.cdel2'?[ghost]:s==='input,button'?[custom,ghost]:[]},srcstat:{textContent:''},wxhint:{style:{}}};
let stored=null,pending=[],writes=0,confirm=async()=>true,paint=async()=>{};
const c=vm.createContext({window:{},$:s=>nodes[s.slice(1)]||null,SRC:{builtin:'内置'},SRCDESC:{},
  localStorage:{getItem:()=>stored,setItem:(_k,v)=>{stored=v}},
  adb:{sources:()=>new Promise((resolve,reject)=>pending.push({resolve,reject}))},
  esc:s=>String(s),hostOf:s=>s,ub64:s=>s,b64:s=>s,busy:(_el,fn)=>fn(),ask:()=>confirm(),removeCustomSource:async()=>{writes++},toast:()=>{},paintPresetState:()=>paint(),invalidateSourceState:()=>{c.window.__srcEpoch=(c.window.__srcEpoch||0)+1;delete c.window.__sourceLive},
  Date,Set,Number,JSON,Promise});
vm.runInContext(html.slice(a,b),c);
vm.runInContext(html.slice(html.indexOf('async function sourceMutation('),html.indexOf('const adb={')),c);
(async()=>{
  const first=c.syncSources(); pending.shift().resolve('builtin|1|内置|12\ncustom_1|1|PRIVATE_NAME|99|https://private.example/list\n_ghost|x|encoded');await first;
  assert(stored&&!stored.includes('PRIVATE')&&!stored.includes('private.example')&&!stored.includes('custom_1'));
  assert.equal(c.showSourceCache(),true);assert.equal(c.window.__sourceLive,undefined);assert.match(nodes.src.innerHTML,/disabled/);assert.match(nodes.srcstat.textContent,/只读/);
  await custom.onclick();await ghost.onclick();assert.equal(writes,0,'只读时旧删除回调不得写入');
  const snapshot=stored;stored=JSON.stringify({...JSON.parse(snapshot),at:Date.now()-300001});assert.equal(c.showSourceCache(),false);
  stored=' '.repeat(65537);assert.equal(c.showSourceCache(),false);
  stored=JSON.stringify({...JSON.parse(snapshot),rows:[{id:'builtin',en:'1',c:1},{id:'builtin',en:'1',c:1}]});assert.equal(c.showSourceCache(),false);
  stored='{broken';assert.equal(c.showSourceCache(),false);
  stored=snapshot;assert.equal(c.showSourceCache(),true);
  custom.disabled=false;ghost.disabled=false;const expiredSync=c.syncSources(),shared=c.syncSources();assert.equal(expiredSync,shared,'同步按钮重复点击合并请求');assert(custom.disabled&&ghost.disabled,'同步中旧控件必须禁用');pending.shift().resolve('builtin|1|内置|12');await expiredSync;
  const old=c.loadSources(),older=pending.shift();const latest=c.loadSources(),newer=pending.shift();
  newer.resolve('builtin|0|内置|7');await latest;const live=c.window.__sourceLive;
  older.resolve('builtin|1|内置|12');await assert.rejects(old,/状态已变化/);assert.equal(c.window.__sourceLive,live,'旧请求不得覆盖成功的同步');
  const fail=c.syncSources();pending.shift().reject(Error('network'));await assert.rejects(fail);assert.equal(c.window.__sourceLive,undefined);assert.match(nodes.srcstat.textContent,/只读/);assert.match(nodes.src.innerHTML,/内置/);
  const again=c.syncSources();pending.shift().resolve('builtin|1|内置|12\ncustom_1|1|n|2|https://example.test');await again;
  let finish;confirm=()=>new Promise(r=>{finish=r});const deletion=custom.onclick();c.sourceReadOnly('只读');finish(true);await deletion;assert.equal(writes,0,'确认期间失去实时状态不得删除');
  const third=c.syncSources();pending.shift().resolve('builtin|1|内置|12\ncustom_1|1|n|2|https://example.test\n_ghost|x|encoded');await third;
  c.window.__sourceLive.at-=300001;await custom.onclick();await ghost.onclick();assert.equal(writes,0,'过期删除回调不得写入');
  const fourth=c.syncSources();pending.shift().resolve('builtin|1|内置|12\ncustom_1|1|n|2|https://example.test');await fourth;
  const expiring=custom.onclick();c.window.__sourceLive.at-=300001;finish(true);await expiring;assert.equal(writes,0,'删除确认期间过期不得写入');
  let finishWrite;const mutation=c.sourceMutation(()=>new Promise(r=>{finishWrite=r}));
  const during=c.loadSources();pending.shift().resolve('builtin|1|内置|12');await assert.rejects(during,/状态已变化/,'写入进行中不得授权读取');finishWrite();await mutation;
  console.log('source summary cache safety: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
