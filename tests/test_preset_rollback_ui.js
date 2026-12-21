const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'../webroot/index.html'),'utf8');
const updateStart=html.indexOf('function updateResultMessage(');
const update=html.slice(updateStart,html.indexOf('\n}',updateStart)+2)+'\n'+
  html.slice(html.indexOf('async function runUpdate('),html.indexOf('// 预设只管理'));
const preset=html.slice(html.indexOf('const PRESET_SOURCES='),html.indexOf('async function applyBrand('));
const roll=html.slice(html.indexOf("$('#bRoll').onclick="),html.indexOf("$('#pLite').onclick="));
assert(update&&preset&&roll);
async function test(){
 let writes=[],messages=[],mode=null,commands=[],checks=[],source='awavenue|0|A|0\nling10007|0|B|0',log={hidden:true,textContent:'',scrollHeight:0};
 const button={classList:{contains:()=>false}};
 const c=vm.createContext({console,Math,Date,Number,Object,Error,SH:'sh adblock',DATA:'/data',__op:true,
   opRecord:{begin:()=>null,finish:()=>{}},
   $:s=>s==='#log'?log:button,ask:async()=>true,chooseUpdateMode:async()=>mode,
   busy:async(_b,fn)=>fn(),setPillText:()=>{},sleep:async()=>{},refresh:async()=>{},loadSources:async()=>{},
   toast:(s,t)=>messages.push([s,t]),execR:async cmd=>{commands.push(cmd);return checks.shift()},
   adb:{sources:async()=>source,sourceSet:async(...a)=>writes.push(a),
     rebuild:async()=>{},update:async()=>{},updateLog:async()=> 'UPDATE_EXIT=1\n'}});
 vm.runInContext(update+'\n'+preset+'\n'+roll,c);
 await c.applyPreset('lite',button);assert.equal(writes.length,0,'cancel must precede every source write');
 mode='quick';await c.applyPreset('lite',button);assert(writes.length>0);assert(messages.some(([s,t])=>s.includes('更新未完成')&&t==='warn'),'download failure must be reported');
 source='awavenue|0|A|10\nling10007|0|B|10';messages=[];checks=[{code:1,out:'rebuild-failed'}];
 await c.applyPreset('lite',button);assert(messages.some(([s,t])=>s.includes('重建或挂载未确认')&&t==='warn'));
 messages=[];checks=[{code:0,out:'apply-deferred'}];await c.applyPreset('lite',button);
 assert(messages.some(([s,t])=>s.includes('应用已延后')&&t==='warn'));
 async function rollback(responses){commands=[];messages=[];checks=responses;await button.onclick({currentTarget:button});}
 await rollback([{code:1,out:'没有可恢复的备份'}]);assert.equal(commands.length,1);assert.equal(messages[0][1],'warn');
 await rollback([{code:1,out:'拦截处于禁用状态'}]);assert.equal(commands.length,1);assert.equal(messages[0][1],'warn');
 await rollback([{code:0,out:''},{code:1,out:'恢复失败'}]);assert.equal(messages[0][1],'warn');
 await rollback([{code:0,out:''},{code:0,out:'没有可恢复的备份'}]);assert.equal(messages[0][1],'warn');
 await rollback([{code:0,out:''},{code:0,out:'已恢复到 上次规则\napply-deferred'}]);assert.equal(messages[0][1],'warn');
 await rollback([{code:0,out:''},{code:0,out:'已恢复到 上次更新前 的规则（100 条）\n注意'}]);assert.equal(commands.length,2);assert.equal(messages[0][1],'ok');
 console.log('preset/rollback UI: OK');
}
test().catch(e=>{console.error(e);process.exitCode=1});
