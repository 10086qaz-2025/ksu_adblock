const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const start=html.indexOf('async function fwStatus(){'),end=html.indexOf('const TABS=',start);
assert(start>=0&&end>start);
const elements={},calls=[],messages=[],timers=[];
let reply;
const ctx=vm.createContext({FW:'fw',curTab:'apps',$:s=>elements[s]||=(Object.create(null)),
  execR:async command=>{calls.push(command);return reply},busy:(_,cb)=>cb(),ask:async()=>true,
  kv:s=>Object.fromEntries(s.trim().split('\n').filter(Boolean).map(l=>l.split('='))),
  toast:(s,t)=>messages.push([s,t]),setTimeout:fn=>timers.push(fn)});
vm.runInContext(html.slice(start,end),ctx);
(async()=>{
  reply={code:0,out:'queued\n'};await elements['#fwOn'].onclick({currentTarget:elements['#fwOn']});
  assert.deepEqual(calls,['fw enable']);assert.match(messages.at(-1)[0],/交给后台/);
  assert(!/已生效|已开启/.test(messages.at(-1)[0]));
  reply={code:0,out:'desired=on\nipv4=on\nipv6=unknown\n'};await ctx.fwStatus();
  assert.match(elements['#fwstat'].textContent,/IPv4 已核对 · IPv6 未知/);
  reply={code:0,out:'queued'};await elements['#fwOff'].onclick({currentTarget:elements['#fwOff']});
  assert.equal(calls.at(-1),'fw disable');assert(!/已关闭/.test(messages.at(-1)[0]));
})().catch(e=>{console.error(e);process.exitCode=1});
