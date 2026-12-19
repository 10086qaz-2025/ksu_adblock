// node tests/test_rules_list_ui.js
const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const elements=new Map();
function $(s){if(!elements.has(s))elements.set(s,{innerHTML:'',textContent:'',hidden:false,open:false,addEventListener(k,f){this[k]=f}});return elements.get(s)}
const pending=[];
const ctx=vm.createContext({$,SR:'rules',esc:s=>s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;'),
  execR(cmd){return new Promise((resolve,reject)=>pending.push({cmd,resolve,reject}))}});
const start=html.indexOf('let RULESET=[], CURSRC=');
const end=html.indexOf("bindFold('#fdToggle'",start);
assert(start>=0&&end>start);
vm.runInContext(html.slice(start,end),ctx);
const reply=(out,code=0)=>pending.shift().resolve({out,code});
const tick=()=>new Promise(r=>setImmediate(r));
(async()=>{
  const old=vm.runInContext('rulesLoad()',ctx);
  const recent=vm.runInContext('rulesLoad()',ctx);
  reply('r1|old|jtj|1|10\n');reply('r2|<new>|jtj|1|20\nr3|legacy|gkd|0|2\n');
  await tick();reply('jtj');reply('jtj');await Promise.all([old,recent]);
  assert.match($('#srcHint').textContent,/20/);
  assert.equal($('#ruleList').innerHTML,'');
  $('#ruleFold').open=true;$('#ruleFold').toggle();
  let rendered=$('#ruleList').innerHTML;
  assert.match(rendered,/&lt;new&gt;/);assert.doesNotMatch(rendered,/>old</);
  assert.match(rendered,/data-act="toggle"/);assert.match(rendered,/data-act="rename"/);assert.match(rendered,/data-act="del"/);
  assert.match(rendered,/历史规则（仅可停用或删除）/);assert.match(rendered,/已关闭/);
  const failure=vm.runInContext('rulesLoad()',ctx);reply('',1);
  await assert.rejects(failure);assert.match($('#srcHint').textContent,/读取失败/);
  const stale=vm.runInContext('rulesLoad()',ctx),staleRejected=assert.rejects(stale),fresh=vm.runInContext('rulesLoad()',ctx);
  reply('',1);reply('r4|fresh|jtj|1|1\n');await tick();reply('jtj');
  await staleRejected;await fresh;assert.match($('#ruleList').innerHTML,/fresh/);
  console.log('rules list UI regression: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
