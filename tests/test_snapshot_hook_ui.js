const fs=require('fs'), vm=require('vm'), assert=require('assert'), path=require('path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const part=(a,b)=>html.slice(html.indexOf(a),html.indexOf(b,html.indexOf(a)));
const code=part('function showSourceCache()', '\nlet sourceSyncPending=null;')+'\n'+
  part('let sourceSyncPending=null;', '\nasync function loadSources()')+'\n'+
  part('function bindFold(', '\nbindFold(\'#srcToggle\'')+'\n'+
  part('  let sourcesLoading=null;', '\n  window.__tabHooks.home=');
const tick=()=>new Promise(r=>setImmediate(r));
function setup(cache=null){
  let readResolve,loadResolve,loadReject,loads=0,reads=0;
  const nodes={src:{innerHTML:'old',querySelectorAll:()=>[input]},srcstat:{textContent:'old'},srcToggle:{dataset:{},textContent:'展开规则源列表'},srcBody:{hidden:true}};
  const input={disabled:false};
  const ctx={window:{__tabHooks:{},__sourceLive:{at:Date.now()-300001},__srcOn:{builtin:true}}, SRC:{builtin:'内置',baseline:'基线'}, MOD:'/module', Date, Set, Number, Object, String, Promise,
    $:s=>nodes[s.slice(1)],esc:s=>s,
    execR:()=>{reads++;return new Promise(r=>readResolve=r)},
    localStorage:{getItem:()=>cache},
    invalidateSourceState(){delete ctx.window.__srcOn;delete ctx.window.__sourceLive;ctx.window.__srcEpoch=(ctx.window.__srcEpoch||0)+1},
    sourceReadOnly(msg){delete ctx.window.__sourceLive;delete ctx.window.__srcOn;input.disabled=true;nodes.srcstat.textContent=msg},
    loadSources(){loads++;ctx.sourceReadOnly('正在同步规则源；当前列表只读');ctx.window.__srcReadSeq=(ctx.window.__srcReadSeq||0)+1;return new Promise((r,j)=>{loadResolve=()=>{const live=ctx.window.__sourceLive={at:Date.now()};nodes.src.innerHTML='live';r(live)};loadReject=j})}
  };
  vm.createContext(ctx);vm.runInContext(code,ctx);ctx.bindFold('#srcToggle','#srcBody',()=>ctx.window.__tabHooks.rules(),true);
  return {ctx,nodes,input,read:s=>readResolve({code:0,out:s}),load:()=>loadResolve(),fail:()=>loadReject(Error('fail')),get loads(){return loads},get reads(){return reads}};
}
const snapshot=f=>`freshness=${f}\nsnapshot=v1\ntime=1700000000\nboot=abc\nsource_builtin=1\n`;
(async()=>{
  let t=setup(JSON.stringify({at:Date.now(),readOnly:true,rows:[{id:'builtin',en:'1',c:123}]}));
  t.nodes.srcToggle.onclick();await tick();assert.equal(t.reads,0);assert.equal(t.loads,0);assert.match(t.nodes.src.innerHTML,/123 行/);assert.match(t.nodes.src.innerHTML,/disabled/);
  t=setup(JSON.stringify({at:Date.now()-300001,readOnly:true,rows:[{id:'builtin',en:'1',c:123}]}));t.nodes.srcToggle.onclick();await tick();assert.equal(t.reads,1);t.read(snapshot('fresh'));await tick();assert.match(t.nodes.srcstat.textContent,/后台快照/);
  t=setup();t.nodes.srcToggle.onclick();await tick();
  assert(t.input.disabled);assert.equal(t.ctx.window.__sourceLive,undefined);assert.equal(t.ctx.window.__srcOn,undefined);
  t.read(snapshot('stale'));await tick();assert.equal(t.loads,1);assert.match(t.nodes.src.innerHTML,/disabled/);
  t.fail();await tick();assert.match(t.nodes.srcstat.textContent,/已过期.*自动同步失败/);assert.match(t.nodes.src.innerHTML,/disabled/);
  t=setup();t.nodes.srcToggle.onclick();await tick();t.ctx.syncSources();assert.equal(t.loads,1);t.load();await tick();t.read(snapshot('fresh'));await tick();assert.equal(t.nodes.src.innerHTML,'live');assert.equal(t.loads,1);
  t=setup();t.nodes.srcToggle.onclick();await tick();t.read(snapshot('fresh'));await tick();assert.equal(t.loads,0);assert.match(t.nodes.src.innerHTML,/disabled/);
  console.log('snapshot hook and fold tests passed');
})().catch(e=>{console.error(e);process.exitCode=1});
