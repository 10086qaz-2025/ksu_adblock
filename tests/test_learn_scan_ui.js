const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function runScan(){'),b=html.indexOf("$('#sMon').onclick",a);assert(a>=0&&b>a);
const log={},messages=[],calls=[];let responses=[];
const c=vm.createContext({DATA:'/state',MOD:'/module',$:()=>log,sleep:async()=>{},
  toast:(m,t)=>messages.push([m,t]),loadCands:async()=>{},monStatus:async()=>{},refresh:async()=>{},
  execR:async cmd=>{calls.push(cmd);const r=responses.shift();if(r instanceof Error)throw r;if(!r)throw Error('unexpected command');return r;}});
vm.runInContext(html.slice(a,b),c);
const job='/state/.learn-ui.ABCD123456';const ok=out=>({code:0,out});
async function run(reply){responses=reply;calls.length=messages.length=0;await c.runScan();}
(async()=>{
  await run([ok(job),ok('DONE\n'),ok('learned\nSCAN_EXIT=4\n'),ok('')]);
  assert.equal(calls.length,4);assert(calls[1].includes(job));assert(calls[2].includes(job));assert.match(messages.at(-1)[0],/规则未确认生效/);
  assert(!calls.join('\n').includes('learn.log'));
  await run([ok('/state/.learn-ui.bad;/tmp/x')]);assert.equal(calls.length,1);assert.match(messages.at(-1)[0],/未知/);
  await run([ok(job),new Error('timeout')]);assert.equal(calls.length,2);assert.match(messages.at(-1)[0],/未知/);
  await run([ok(job),ok('SCAN_EXIT=0\n'),ok('')]);assert.equal(messages.at(-1)[1],'ok');
  const start=html.indexOf("$('#bScan').onclick"),end=html.indexOf('// ---- 拦截统计 ----',start);
  assert(start>=0&&end>start);
  const bScan={};let scans=0,status=ok('monitored=2\n');
  vm.runInNewContext(html.slice(start,end),{$:()=>bScan,LS:'learn',busy:(_,fn)=>fn(),
    execR:async cmd=>{assert.equal(cmd,'learn status');return status},
    kv:s=>Object.fromEntries(s.trim().split('\n').map(x=>x.split('='))),
    toast:(m,t)=>messages.push([m,t]),runScan:async()=>{scans++}});
  await bScan.onclick({currentTarget:bScan});assert.equal(scans,1);
  status=ok('monitored=0\n');await bScan.onclick({currentTarget:bScan});
  assert.equal(scans,1);assert.match(messages.at(-1)[0],/没有已保存/);
  status={code:1,out:'monitored=2\n'};await bScan.onclick({currentTarget:bScan});
  assert.equal(scans,1);assert.match(messages.at(-1)[0],/未提交扫描/);
})().catch(e=>{console.error(e);process.exitCode=1});
