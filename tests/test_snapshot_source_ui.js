const fs = require('fs');
const vm = require('vm');
const assert = require('assert');
const html = fs.readFileSync(require('path').join(__dirname, '../webroot/index.html'), 'utf8');
const code = html.slice(html.indexOf('async function showSourceSnapshot()'), html.indexOf('\nlet sourceSyncPending=null;'));
const nodes = {src: {innerHTML: ''}, srcstat: {textContent: ''}};
let resolveRead, command;
const ctx = {window: {}, SRC: {builtin:'内置（30 条）', baseline:'基线 7.6 万条（离线）'}, MOD:'/module', sourceSyncPending:null, sourceSyncVersion:0,
  $: s => nodes[s.slice(1)], esc:s=>s,
  invalidateSourceState:()=>{delete ctx.window.__srcOn; delete ctx.window.__sourceLive; ctx.window.__srcEpoch=(ctx.window.__srcEpoch||0)+1},
  sourceReadOnly:s=>{ nodes.srcstat.textContent=s; delete ctx.window.__sourceLive; },
  execR:c=>{command=c; return new Promise(resolve=>{resolveRead=resolve})}};
vm.createContext(ctx); vm.runInContext(code,ctx);
const good='freshness=fresh\nsnapshot=v1\ntime=1700000000\nboot=abc-123\nsource_builtin=1\n';
async function read(text, mutation=()=>{}) {const p=ctx.showSourceSnapshot(); mutation(); resolveRead({code:0,out:text}); return p;}
(async()=>{
  assert.equal((await read(good)).fresh,true); assert.equal(command,'sh /module/scripts/snapshot.sh read');
  assert.match(nodes.srcstat.textContent,/采集时间/); assert.match(nodes.srcstat.textContent,/未过期/);
  assert.match(nodes.src.innerHTML,/disabled checked/); assert.match(nodes.src.innerHTML,/状态未知/);
  assert(!nodes.src.innerHTML.includes('30 条')); assert(!nodes.src.innerHTML.includes('7.6 万条')); assert.equal(ctx.window.__sourceLive,undefined);
  for(const text of [good+'source_builtin=0\n',good+'source_custom_x=1\n',good.replace('source_builtin=1','source_baseline=1'),good.replace('freshness=fresh','freshness=unknown')]) assert.equal(await read(text),false);
  nodes.src.innerHTML='live';
  assert.equal(await read(good,()=>{ctx.sourceSyncVersion++}),false); assert.equal(nodes.src.innerHTML,'live');
  assert.equal(await read(good,()=>{ctx.sourceSyncPending={}}),false); assert.equal(nodes.src.innerHTML,'live'); ctx.sourceSyncPending=null;
  assert.equal(await read(good,()=>{ctx.window.__srcWrites=1}),false); assert.equal(nodes.src.innerHTML,'live');
  console.log('snapshot source UI tests passed');
})().catch(e=>{console.error(e);process.exitCode=1});
