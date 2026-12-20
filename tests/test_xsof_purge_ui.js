const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const a=html.indexOf("$('#xsofPurge').onclick="),b=html.indexOf('// ---- 从其他模块导入规则 ----',a);assert(a>=0&&b>a);
const offStart=html.indexOf("$('#xsofOff').onclick="),offEnd=html.indexOf('// XSOF 自己的恢复入口',offStart);assert(offStart>=0&&offEnd>offStart);
const button={},messages=[];let response={code:1,out:'fail=残留'};
const c=vm.createContext({$:()=>button,SY:'system',busy:async(_b,f)=>f(),ask:async()=>true,execR:async()=>response,sysStatus:async()=>{},toast:(s,t)=>messages.push([s,t])});
vm.runInContext(html.slice(a,b),c);
(async()=>{
 await button.onclick({currentTarget:button});assert.equal(messages.at(-1)[1],'warn');
 response={code:0,out:''};await button.onclick({currentTarget:button});assert.equal(messages.at(-1)[1],'warn');
 response={code:0,out:'unexpected'};await button.onclick({currentTarget:button});assert.equal(messages.at(-1)[1],'warn');
 response={code:0,out:'已清空行为库（原 3M）\n'};await button.onclick({currentTarget:button});assert.equal(messages.at(-1)[1],'ok');
 vm.runInContext(html.slice(offStart,offEnd),c);
 response={code:0,out:'legacy_unknown=5\nskip_purge=1'};await button.onclick({currentTarget:button});assert.equal(messages.at(-1)[1],'warn');
 console.log('XSOF purge UI failure handling: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
