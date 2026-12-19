const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#bStReset').onclick="),b=html.indexOf('// 定时刷新',a);assert(a>=0&&b>a);
const button={},messages=[];let result={code:1,out:''},refreshes=0;
const c=vm.createContext({$:()=>button,STS:'sh stats',ask:async()=>true,busy:async(_b,fn)=>fn(),
  execR:async()=>result,refresh:async()=>{refreshes++},loadStats:async()=>{},toast:(s,t)=>messages.push([s,t])});
vm.runInContext(html.slice(a,b),c);
(async()=>{
  await button.onclick({currentTarget:button});assert.equal(messages[0][1],'warn');assert.equal(refreshes,1);
  messages.length=0;result={code:0,out:'unexpected'};await button.onclick({currentTarget:button});assert.equal(messages[0][1],'warn');
  messages.length=0;result={code:0,out:'ok\n'};await button.onclick({currentTarget:button});assert.equal(messages[0][0],'统计已清零');
  console.log('统计重置失败提示: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
