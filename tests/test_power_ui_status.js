const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('// ---- 省电模式 ----'),b=html.indexOf('// ---- 开屏广告自动跳过 ----',a);assert(a>=0&&b>a);
const nodes={},messages=[];let mode='bad';
function $(s){return nodes[s]||(nodes[s]={value:'60',checked:false,textContent:'',innerHTML:'',handlers:{},addEventListener(k,f){this.handlers[k]=f},classList:{remove(){},toggle(){}}})}
const good='mode=balanced\neff=balanced\nbattery=80\ncharging=0\nguard=60\nstats=300\nlearn=3600\nrescan_h=12\ntries=5\nui_poll=30\nupd_days=1\ncharge_only=1\n';
const c=vm.createContext({$,PWS:'power',pollSec:30,startPoll:()=>{},busy:async(_b,f)=>f(),toast:(s,t)=>messages.push([s,t]),
  document:{querySelectorAll:()=>[]},kv:s=>Object.fromEntries(s.split('\n').filter(x=>x.includes('=')).map(x=>x.split('='))),
  execR:async cmd=>cmd==='power get'?{code:mode==='getfail'?1:0,out:good}:{code:mode==='bad'?1:0,out:'ok\n'}});
vm.runInContext(html.slice(a,b),c);
(async()=>{
 mode='getfail';await c.loadPower();assert.match($('#pwNote').textContent,/未知/);
 mode='bad';const btn={dataset:{m:'balanced'},closest(){return this}};await $('#pwSeg').handlers.click({target:btn});await new Promise(setImmediate);assert.equal(messages.at(-1)[1],'warn');
 messages.length=0;await $('#bPwReset').onclick({currentTarget:{}});assert.equal(messages.at(-1)[1],'warn');
 messages.length=0;mode='ok';await $('#bPwReset').onclick({currentTarget:{}});assert.match(messages.at(-1)[0],/等待后台读取/);
 console.log('power UI failure handling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
