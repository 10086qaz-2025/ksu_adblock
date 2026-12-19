// 回归：规则开关布局及历史规则仅允许关闭。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(require('node:path').join(__dirname, '../webroot/index.html'), 'utf8');
assert.match(html, /\.sw\{display:inline-block;/);
assert.match(html, /<details class="note" id="ruleFold"><summary>规则列表<\/summary><div id="ruleList"><\/div><\/details>/);
assert.match(html, /id="apkStat"[^>]*white-space:pre-line/);
const els = {'#ruleList':{innerHTML:'',addEventListener(type, fn){this[type]=fn}}, '#srcHint':{}, '#srcSwitch':{}, '#ruleSourceStatus':{}};
let calls=[];
const ctx=vm.createContext({$:id=>els[id], esc:s=>s, toast(){}, execR:async cmd=>{calls.push(cmd);return {code:0}}, rulesLoad:async()=>{}, skipStatus:async()=>{}, apkRefresh:async()=>{}, SR:'skiprules'});
vm.runInContext("let CURSRC='jtj'; let RULESET=[{id:'r1',name:'普通',src:'jtj',on:true,n:1},{id:'r2',name:'历史',src:'gkd',on:true,n:1},{id:'r3',name:'旧规则',src:'gkd',on:false,n:1}];",ctx);
let a=html.indexOf('function rulesRender(){'), b=html.indexOf("bindFold('#fdToggle'",a);
assert(a>=0&&b>a); vm.runInContext(html.slice(a,b),ctx); vm.runInContext('rulesRender()',ctx);
assert.match(els['#ruleList'].innerHTML, /data-act="toggle" data-rid="r1" checked/);
assert.match(els['#ruleList'].innerHTML, /data-act="toggle" data-rid="r2" checked/);
assert.doesNotMatch(els['#ruleList'].innerHTML, /data-act="toggle" data-rid="r3"/);
a=html.indexOf("$('#ruleList').addEventListener('change'"); b=html.indexOf("$('#ruleList').addEventListener('click'",a);
assert(a>=0&&b>a); vm.runInContext(html.slice(a,b),ctx);
(async()=>{
  await els['#ruleList'].change({target:{dataset:{act:'toggle',rid:'r2'},checked:false}});
  assert.deepEqual(calls,['skiprules toggle r2 0']);
  await els['#ruleList'].change({target:{dataset:{act:'toggle',rid:'r3'},checked:true}});
  assert.equal(calls.length,1);
  console.log('skip rule list UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
