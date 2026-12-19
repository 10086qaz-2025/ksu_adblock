// Run with node tests/test_splash_ui_consent.js; no Android commands are executed.
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../webroot/index.html'),'utf8');
const els=new Map(), calls=[], messages=[];
let consent=false, fail=false;
function $(id){if(!els.has(id))els.set(id,{dataset:{},innerHTML:'',addEventListener(_e,f){this.handler=f}});return els.get(id)}
const ctx=vm.createContext({$,SP:'splash',_spOpen:false, document:{addEventListener(){}},
  busy:(_b,f)=>f(),ask:async s=>{messages.push(s);return consent},
  execR:async c=>{calls.push(c);return {code:fail?1:0,out:'locked=1'}},
  exec:async c=>{calls.push(c);return c.includes('list')?'com.test|cache/ad|已锁定|0':'locked=0'},
  toast:(s)=>messages.push(s),loadSplash:async()=>{calls.push('readback')},splashStatus:async()=>{},
  kv:()=>({locked:'0'}),b64:x=>x});
function run(start,end){const a=html.indexOf(start),b=html.indexOf(end,a);assert(a>=0&&b>a);vm.runInContext(html.slice(a,b),ctx)}
run("$('#splist').addEventListener('click'",'// 通用折叠');
run("$('#sApply').onclick=","$('#sDisc').onclick=");
run("$('#spcand').addEventListener('click'",'// ---- 实时域名观察 ----');
const one=()=>$('#splist').handler({target:{dataset:{p:'com.test',r:'cache/ad',st:'未锁'}}});
const all=()=>$('#sApply').onclick({currentTarget:{}});
const add=()=>$('#spcand').handler({target:{dataset:{add:'com.test',rel:'cache/ad'}}});
(async()=>{
 for(const action of [one,all,add]){
  calls.length=0;messages.length=0;consent=false;await action();
  assert.equal(calls.length,0,'declining confirmation must not execute commands');
  assert.match(messages[0],/立即/);assert.match(messages[0],/正常缓存/);
  calls.length=0;messages.length=0;consent=true;fail=true;await action();
  assert(calls.some(c=>c.includes('splash apply')||c.includes('splash add')));
  assert(messages.some(m=>/失败|未能/.test(m)),'failure must be reported');
 }
 calls.length=0;messages.length=0;consent=true;fail=false;await one();
 assert(calls.some(c=>c==='splash apply com.test'));
 assert(calls.some(c=>c==='splash list'));
 calls.length=0;await add();assert(calls.some(c=>c==='splash apply com.test'));assert(calls.includes('splash list'));
 calls.length=0;await all();assert(calls.includes('readback'));
 console.log('splash consent regression: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
