const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf('async function runScan(){'),b=html.indexOf("$('#sMon').onclick",a);assert(a>=0&&b>a);
async function scenario(mode){
  const box={hidden:true,textContent:'',scrollHeight:0},messages=[];let n=0,reloads=0;
  const c=vm.createContext({$:()=>box,DATA:'/state',MOD:'/module',sleep:async()=>{},
    execR:async()=>{n++;if(mode==='error'&&n===2)throw Error('timeout');if(n===1)return {code:0,out:'/state/.learn-ui.ABCD123456\n'};return {code:0,out:mode==='done'?'finished\nSCAN_EXIT=0\n':''}},
    loadCands:async()=>{reloads++},monStatus:async()=>{},refresh:async()=>{},toast:(s,t)=>messages.push([s,t])});
  vm.runInContext(html.slice(a,b),c);await c.runScan();return{box,messages,reloads};
}
(async()=>{
  for(const mode of ['error','timeout']){const r=await scenario(mode);assert.match(r.messages.at(-1)[0],/结果未知/);assert.equal(r.reloads,0)}
  const done=await scenario('done');assert.match(done.messages.at(-1)[0],/仍需核查/);assert.equal(done.reloads,1);
  console.log('scan feedback UI: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
